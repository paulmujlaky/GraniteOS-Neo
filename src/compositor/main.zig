//! The Neo compositor: it draws every window and takes all input.

const std = @import("std");

const Server = @import("server.zig").Server;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// Usage: neo-compositor [command]
pub fn main(init: std.process.Init.Minimal) !void {

    wlr.log.init(.err, null);
    Server.ignorePipes(true);

    try server.init();
    defer server.deinit();

    const arguments = init.args.vector;
    if (arguments.len > 1) server.command = arguments[1];

    const loop = server.wl_server.getEventLoop();

    for ([_]std.c.SIG{ .INT, .TERM }) |signal| _ = try loop.addSignal(*wl.Server, @intCast(@intFromEnum(signal)), stop, server.wl_server);

    var name: [11]u8 = undefined;
    const socket = try server.wl_server.addSocketAuto(&name);

    try server.backend.start();

    _ = setenv("WAYLAND_DISPLAY", socket, 1);
    _ = setenv("XDG_CURRENT_DESKTOP", "Neo", 1);
    _ = setenv("XDG_SESSION_TYPE", "wayland", 1);

    if (server.xwayland) |xwayland| _ = setenv("DISPLAY", xwayland.display_name, 1);

    // Services that start on demand, such as portals, need to find the display too.
    Server.run(&.{ "dbus-update-activation-environment", "--systemd", "WAYLAND_DISPLAY", "DISPLAY", "XDG_CURRENT_DESKTOP", "XDG_SESSION_TYPE", null });

    server.runCommand();
    server.wl_server.run();

}

fn stop(_: c_int, wl_server: *wl.Server) c_int {

    wl_server.terminate();

    return 0;

}
