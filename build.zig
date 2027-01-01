const std = @import("std");

const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Leave out debug information, which differs from build to build");

    const compositor = b.createModule(.{

        .root_source_file = b.path("src/compositor/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .link_libc = true,

    });

    compositor.addImport("wayland", protocols(b));
    compositor.addImport("xkbcommon", b.dependency("xkbcommon", .{}).module("xkbcommon"));
    compositor.addImport("pixman", b.dependency("pixman", .{}).module("pixman"));
    compositor.addImport("wlroots", wlroots(b, target, compositor));

    const drawing = b.addTranslateC(.{

        .root_source_file = b.path("src/compositor/drawing.h"),
        .target = target,
        .optimize = optimize,

    });

    drawing.linkSystemLibrary("pangocairo", .{});
    compositor.addImport("drawing", drawing.createModule());

    // SceneFX replaces the wlroots scene functions of the same names, so it must come first.
    compositor.linkSystemLibrary("scenefx-0.5", .{});

    for ([_][]const u8{ "wlroots-0.20", "wayland-server", "xkbcommon", "pixman-1", "libinput", "pangocairo" }) |library| {

        compositor.linkSystemLibrary(library, .{});

    }

    const executable = b.addExecutable(.{

        .name = "neo-compositor",
        .root_module = compositor,

    });

    b.installArtifact(executable);

    const run = b.addRunArtifact(executable);

    run.addPassthruArgs();
    b.step("run", "Run the compositor").dependOn(&run.step);

    const tests = b.addTest(.{

        .root_module = b.createModule(.{

            .root_source_file = b.path("src/compositor/tests.zig"),
            .target = target,
            .optimize = optimize,

        }),

    });

    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);

}

/// The Wayland protocols the compositor and the wlroots bindings name.
fn protocols(b: *std.Build) *std.Build.Module {

    const scanner = Scanner.create(b, .{});

    for ([_][]const u8{

        "stable/tablet/tablet-v2.xml",
        "stable/xdg-shell/xdg-shell.xml",
        "staging/color-management/color-management-v1.xml",
        "staging/cursor-shape/cursor-shape-v1.xml",
        "unstable/linux-dmabuf/linux-dmabuf-unstable-v1.xml",
        "unstable/pointer-constraints/pointer-constraints-unstable-v1.xml",
        "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml",

    }) |path| scanner.addSystemProtocol(path);

    scanner.generate("wl_compositor", 6);
    scanner.generate("wl_subcompositor", 1);
    scanner.generate("wl_shm", 2);
    scanner.generate("wl_output", 4);
    scanner.generate("wl_seat", 9);
    scanner.generate("wl_data_device_manager", 3);
    scanner.generate("xdg_wm_base", 6);
    scanner.generate("zwp_tablet_manager_v2", 1);
    scanner.generate("wp_color_manager_v1", 2);
    scanner.generate("wp_cursor_shape_manager_v1", 1);
    scanner.generate("zwp_linux_dmabuf_v1", 4);
    scanner.generate("zwp_pointer_constraints_v1", 1);
    scanner.generate("zxdg_decoration_manager_v1", 1);

    return b.createModule(.{ .root_source_file = scanner.result });

}

/// The wlroots bindings, sharing `user`'s protocols and libraries.
fn wlroots(b: *std.Build, target: std.Build.ResolvedTarget, user: *std.Build.Module) *std.Build.Module {

    const module = b.dependency("wlroots", .{}).module("wlroots");

    for ([_][]const u8{ "wayland", "xkbcommon", "pixman" }) |name| module.addImport(name, user.import_table.get(name).?);

    module.resolved_target = target;
    module.linkSystemLibrary("wlroots-0.20", .{});

    return module;

}
