//! The user at the machine: keyboards, pointing devices, shortcuts, and the window they type into.

const std = @import("std");

const tile = @import("tile.zig");

const Arrow = tile.Arrow;
const Window = @import("window.zig").Window;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");
const xkb = @import("xkbcommon");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;
const log = std.log.scoped(.seat);

/// Key repeats each second, and milliseconds before the first.
const repeat_rate = 30;
const repeat_delay = 400;

pub const Seat = struct {

    wlr_seat: *wlr.Seat,

    /// Every keyboard, acting as one.
    keyboards: *wlr.KeyboardGroup,

    /// The window in use.
    focused: ?*Window = null,

    /// A menu of an X11 app that took the keyboard from its window.
    borrower: ?*wlr.Surface = null,

    /// How many windows back Alt+Tab has gone, while Alt is held.
    back: ?usize = null,

    /// Keys whose press was a shortcut, so that apps do not hear the release.
    taken: std.StaticBitSet(768) = .empty,

    drag_icon: ?*wlr.SceneTree = null,

    new_input: wl.Listener(*wlr.InputDevice) = .init(onInput),
    key: wl.Listener(*wlr.Keyboard.event.Key) = .init(onKey),
    modifiers: wl.Listener(*wlr.Keyboard) = .init(onModifiers),

    request_set_cursor: wl.Listener(*wlr.Seat.event.RequestSetCursor) = .init(onSetCursor),
    request_set_shape: wl.Listener(*wlr.CursorShapeManagerV1.event.RequestSetShape) = .init(onSetShape),
    request_set_selection: wl.Listener(*wlr.Seat.event.RequestSetSelection) = .init(onSetSelection),
    request_set_primary: wl.Listener(*wlr.Seat.event.RequestSetPrimarySelection) = .init(onSetPrimary),
    request_start_drag: wl.Listener(*wlr.Seat.event.RequestStartDrag) = .init(onRequestDrag),
    start_drag: wl.Listener(*wlr.Drag) = .init(onStartDrag),
    grab_end: wl.Listener(*wlr.Seat.KeyboardGrab) = .init(onGrabEnd),
    icon_gone: wl.Listener(*wlr.Drag.Icon) = .init(onIconGone),

    pub fn init(self: *Seat) !void {

        const wlr_seat = try wlr.Seat.create(server.wl_server, "seat0");
        const keyboards = try wlr.KeyboardGroup.create();

        self.* = .{

            .wlr_seat = wlr_seat,
            .keyboards = keyboards,

        };

        const context = xkb.Context.new(.no_flags) orelse return error.OutOfMemory;
        defer context.unref();

        // The layout comes from the XKB_DEFAULT variables until Settings can choose one.
        const keymap = xkb.Keymap.newFromNames(context, null, .no_flags) orelse return error.KeymapFailed;
        defer keymap.unref();

        if (!keyboards.keyboard.setKeymap(keymap)) return error.KeymapFailed;
        keyboards.keyboard.setRepeatInfo(repeat_rate, repeat_delay);

        keyboards.keyboard.events.key.add(&self.key);
        keyboards.keyboard.events.modifiers.add(&self.modifiers);

        wlr_seat.setKeyboard(&keyboards.keyboard);

        const shapes = try wlr.CursorShapeManagerV1.create(server.wl_server, 1);

        shapes.events.request_set_shape.add(&self.request_set_shape);
        wlr_seat.events.request_set_cursor.add(&self.request_set_cursor);
        wlr_seat.events.request_set_selection.add(&self.request_set_selection);
        wlr_seat.events.request_set_primary_selection.add(&self.request_set_primary);
        wlr_seat.events.request_start_drag.add(&self.request_start_drag);
        wlr_seat.events.start_drag.add(&self.start_drag);
        wlr_seat.events.keyboard_grab_end.add(&self.grab_end);

        server.backend.events.new_input.add(&self.new_input);

        // The pointer is always there, even before a mouse is.
        wlr_seat.setCapabilities(.{ .pointer = true, .keyboard = true });

    }

    pub fn deinit(self: *Seat) void {

        inline for (.{

            "new_input",
            "key",
            "modifiers",
            "request_set_cursor",
            "request_set_shape",
            "request_set_selection",
            "request_set_primary",
            "request_start_drag",
            "start_drag",
            "grab_end",

        }) |name| @field(self, name).link.remove();

        self.keyboards.destroy();

    }

    // Focus.

    /// Brings `window` forward and gives it the keyboard.
    pub fn focus(self: *Seat, window: *Window) void {

        window.raise();

        // While Alt+Tab is under way, the order of use stays as it was.
        if (self.back == null) promote(window);

        if (self.focused == window) return;

        self.closeMenus();

        const old = self.focused;
        self.focused = window;

        if (old) |other| other.setActive(false);

        window.setActive(true);
        self.enter(window.mainSurface());

        server.pointer.constrain();

    }

    /// Gives the keyboard to the window last used among those in view, if the one that had it is gone from view.
    pub fn refocus(self: *Seat) void {

        if (self.focused) |window| {

            if (window.visible()) return;

            self.focused = null;
            window.setActive(false);

        }

        self.closeMenus();
        self.wlr_seat.keyboardNotifyClearFocus();

        for (server.recent.items) |window| {

            if (window.visible()) return self.focus(window);

        }

        server.pointer.constrain();

    }

    /// Lets go of a window that is going away.
    pub fn forget(self: *Seat, window: *Window) void {

        if (self.focused == window) self.focused = null;

    }

    /// Closes an app's open menus, which hold on to the keyboard.
    fn closeMenus(self: *Seat) void {

        if (self.wlr_seat.drag == null and self.wlr_seat.pointerHasGrab()) self.wlr_seat.pointerEndGrab();

    }

    /// A menu or drag let go of the keyboard, which may have changed hands meanwhile.
    fn onGrabEnd(listener: *wl.Listener(*wlr.Seat.KeyboardGrab), _: *wlr.Seat.KeyboardGrab) void {

        const self: *Seat = @fieldParentPtr("grab_end", listener);

        if (self.borrower) |surface| return self.enter(surface);
        if (self.focused) |window| self.enter(window.mainSurface());

    }

    fn promote(window: *Window) void {

        const list = &server.recent;

        _ = list.orderedRemove(std.mem.indexOfScalar(*Window, list.items, window).?);
        list.insertAssumeCapacity(0, window);

    }

    fn enter(self: *Seat, surface: *wlr.Surface) void {

        const keyboard = &self.keyboards.keyboard;

        var held: [keyboard.keycodes.len]u32 = undefined;
        var count: usize = 0;

        for (keyboard.keycodes[0..keyboard.num_keycodes]) |key| {

            if (key < self.taken.capacity() and self.taken.isSet(key)) continue;

            held[count] = key;
            count += 1;

        }

        self.wlr_seat.keyboardNotifyEnter(surface, held[0..count], &keyboard.modifiers);

    }

    /// Gives the keyboard to an X11 menu, whose window stays the one in use.
    pub fn borrow(self: *Seat, surface: *wlr.Surface) void {

        self.borrower = surface;
        self.enter(surface);

    }

    pub fn giveBack(self: *Seat, surface: *wlr.Surface) void {

        if (self.borrower != surface) return;

        self.borrower = null;
        if (self.focused) |window| self.enter(window.mainSurface());

    }

    // Devices.

    fn onInput(listener: *wl.Listener(*wlr.InputDevice), device: *wlr.InputDevice) void {

        const self: *Seat = @fieldParentPtr("new_input", listener);

        switch (device.type) {

            .keyboard => {

                const keyboard = device.toKeyboard();

                _ = keyboard.setKeymap(self.keyboards.keyboard.keymap);
                if (!self.keyboards.addKeyboard(keyboard)) log.err("could not add keyboard {?s}", .{device.name});

            },
            .pointer => {

                setUpTouchpad(device);
                server.pointer.cursor.attachInputDevice(device);

                // Neo in a window of another desktop has a pointer for each display.
                const name = @as(*const ?[*:0]const u8, @ptrCast(&device.toPointer().output_name)).* orelse return;

                for (server.outputs.items) |output| {

                    if (std.mem.orderZ(u8, output.wlr_output.name, name) == .eq) server.pointer.cursor.mapInputToOutput(device, output.wlr_output);

                }

            },
            else => {},

        }

    }

    fn onModifiers(listener: *wl.Listener(*wlr.Keyboard), keyboard: *wlr.Keyboard) void {

        const self: *Seat = @fieldParentPtr("modifiers", listener);

        // Letting go of Alt settles on the window Alt+Tab reached.
        if (self.back != null and !keyboard.getModifiers().alt) {

            self.back = null;
            if (self.focused) |window| promote(window);

        }

        self.wlr_seat.keyboardNotifyModifiers(&keyboard.modifiers);

    }

    fn onKey(listener: *wl.Listener(*wlr.Keyboard.event.Key), event: *wlr.Keyboard.event.Key) void {

        const self: *Seat = @fieldParentPtr("key", listener);
        const known = event.keycode < self.taken.capacity();

        if (event.state == .pressed) {

            // Taken before it acts, since it may bring up an app that is then told which keys are down.
            if (known) self.taken.set(event.keycode);
            if (self.shortcut(event.keycode + 8)) return;
            if (known) self.taken.unset(event.keycode);

        } else if (known and self.taken.isSet(event.keycode)) {

            self.taken.unset(event.keycode);
            return;

        }

        self.wlr_seat.keyboardNotifyKey(event.time_msec, event.keycode, event.state);

    }

    /// Runs the shortcut that `key` completes, if there is one.
    fn shortcut(self: *Seat, key: u32) bool {

        const keyboard = &self.keyboards.keyboard;
        const state = keyboard.xkb_state orelse return false;
        const held = keyboard.getModifiers();

        for (state.keyGetSyms(key)) |symbol| {

            const first = @intFromEnum(xkb.Keysym.XF86Switch_VT_1);
            const number = @intFromEnum(symbol);

            if (number >= first and number < first + 12) {

                if (server.session) |session| session.changeVt(number - first + 1) catch log.err("could not switch terminal", .{});
                return true;

            }

        }

        // The key as printed, whatever Shift makes of it.
        const symbols = keyboard.keymap.?.keyGetSymsByLevel(key, state.keyGetLayout(key), 0);
        const symbol = if (symbols.len == 1) symbols[0] else return false;

        if (held.alt and !held.logo and !held.ctrl) switch (symbol) {

            .Tab => {

                self.cycle(held.shift);
                return true;

            },
            .F4 => {

                if (self.focused) |window| server.askClose(window);
                return true;

            },
            else => {},

        };

        if (held.ctrl and held.alt and symbol == xkb.Keysym.t) {

            server.runCommand();
            return true;

        }

        if (!held.logo or held.alt) return false;

        const arrow: Arrow = switch (symbol) {

            .Left => .left,
            .Right => .right,
            .Up => .up,
            .Down => .down,
            else => return false,

        };

        if (held.ctrl) {

            switch (arrow) {

                .left => server.switchWorkspace(-1, held.shift),
                .right => server.switchWorkspace(1, held.shift),
                else => {},

            }

            return true;

        }

        if (self.focused) |window| {

            if (held.shift) {

                if (server.outputBeside(window.output, arrow)) |output| window.cross(output, window.tile);

            } else server.step(window, arrow);

        }

        return true;

    }

    /// Goes to the next window in the order of use, or the one before with `reverse`, in this workspace.
    fn cycle(self: *Seat, reverse: bool) void {

        const windows = server.recent.items;
        if (windows.len == 0) return;

        var at = self.back orelse 0;

        // With nothing in use, as when all are minimized, the first step is to the first window.
        if (self.back == null and self.focused == null and !reverse) at = windows.len - 1;

        for (windows) |_| {

            at = if (reverse) (at + windows.len - 1) % windows.len else (at + 1) % windows.len;

            const window = windows[at];

            if (window.workspace != server.workspaces.current) continue;

            self.back = at;
            window.setMinimized(false);

            return self.focus(window);

        }

    }

    // Requests from apps.

    fn onSetCursor(_: *wl.Listener(*wlr.Seat.event.RequestSetCursor), event: *wlr.Seat.event.RequestSetCursor) void {

        if (server.pointer.wear(event.seat_client)) server.pointer.cursor.setSurface(event.surface, event.hotspot_x, event.hotspot_y);

    }

    fn onSetShape(_: *wl.Listener(*wlr.CursorShapeManagerV1.event.RequestSetShape), event: *wlr.CursorShapeManagerV1.event.RequestSetShape) void {

        if (event.device_type != .pointer or !server.pointer.wear(event.seat_client)) return;

        server.pointer.cursor.setXcursor(server.pointer.images, wlr.CursorShapeManagerV1.shapeName(event.shape));

    }

    fn onSetSelection(listener: *wl.Listener(*wlr.Seat.event.RequestSetSelection), event: *wlr.Seat.event.RequestSetSelection) void {

        const self: *Seat = @fieldParentPtr("request_set_selection", listener);

        self.wlr_seat.setSelection(event.source, event.serial);

    }

    fn onSetPrimary(listener: *wl.Listener(*wlr.Seat.event.RequestSetPrimarySelection), event: *wlr.Seat.event.RequestSetPrimarySelection) void {

        const self: *Seat = @fieldParentPtr("request_set_primary", listener);

        self.wlr_seat.setPrimarySelection(event.source, event.serial);

    }

    fn onRequestDrag(listener: *wl.Listener(*wlr.Seat.event.RequestStartDrag), event: *wlr.Seat.event.RequestStartDrag) void {

        const self: *Seat = @fieldParentPtr("request_start_drag", listener);

        if (self.wlr_seat.validatePointerGrabSerial(event.origin, event.serial)) {

            self.wlr_seat.startPointerDrag(event.drag, event.serial);

        } else if (event.drag.source) |source| source.destroy();

    }

    fn onStartDrag(listener: *wl.Listener(*wlr.Drag), drag: *wlr.Drag) void {

        const self: *Seat = @fieldParentPtr("start_drag", listener);

        const icon = drag.icon orelse return;

        // The tree goes with the icon.
        self.drag_icon = server.overlays.createSceneDragIcon(icon) catch return;
        icon.events.destroy.add(&self.icon_gone);

        self.moveDragIcon();

    }

    fn onIconGone(listener: *wl.Listener(*wlr.Drag.Icon), _: *wlr.Drag.Icon) void {

        const self: *Seat = @fieldParentPtr("icon_gone", listener);

        listener.link.remove();
        self.drag_icon = null;

    }

    pub fn moveDragIcon(self: *Seat) void {

        const tree = self.drag_icon orelse return;
        const cursor = server.pointer.cursor;

        tree.node.setPosition(@intFromFloat(@round(cursor.x)), @intFromFloat(@round(cursor.y)));

    }

};

extern fn libinput_device_config_tap_get_finger_count(device: *anyopaque) c_int;
extern fn libinput_device_config_tap_set_enabled(device: *anyopaque, enabled: c_int) c_int;
extern fn libinput_device_config_scroll_set_natural_scroll_enabled(device: *anyopaque, enabled: c_int) c_int;

/// Gives touchpads the tap-to-click and scrolling people expect of them.
fn setUpTouchpad(device: *wlr.InputDevice) void {

    const libinput: *anyopaque = @ptrCast(device.getLibinputDevice() orelse return);

    if (libinput_device_config_tap_get_finger_count(libinput) == 0) return;

    _ = libinput_device_config_tap_set_enabled(libinput, 1);
    _ = libinput_device_config_scroll_set_natural_scroll_enabled(libinput, 1);

}
