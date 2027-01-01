//! An app's surfaces in the scene. wlroots lays them out at their own size; while a window moves between looks, this stretches and fades
//! them to match, with the window's rounded corners cut from them.

const std = @import("std");

const fx = @import("scenefx.zig");

const wlr = @import("wlroots");

const gpa = std.heap.c_allocator;

/// Apps choose where their surfaces go and how large they are, so both are kept within a range that is safe to add up.
const far = 1 << 28;

/// How an app's surfaces are drawn.
pub const Fit = struct {

    /// The part of the app's surfaces to show, in the coordinates of its main surface.
    clip: wlr.Box,

    /// How far that part is stretched.
    across: f64 = 1,
    down: f64 = 1,

    opacity: f64 = 1,

    /// Radii cut from the corners of the part shown, already scaled.
    corners: fx.Corners = .{},

    fn x(self: Fit, value: i32) i32 {

        return stretched(value, self.clip.x, self.across);

    }

    fn y(self: Fit, value: i32) i32 {

        return stretched(value, self.clip.y, self.down);

    }

};

/// Draws the surfaces in `tree` as `fit` says, with the clip's top left corner at `left` and `top`.
pub fn arrange(tree: *wlr.SceneTree, left: i32, top: i32, fit: Fit) void {

    // Where the main surface's own origin lands.
    tree.node.setPosition(left + fit.x(0), top + fit.y(0));
    place(tree, 0, 0, fit);

}

/// Places the surface at `x`, `y` and those above and below it. wlroots puts the surface first under its tree and its subsurfaces each in
/// a tree of their own.
fn place(tree: *wlr.SceneTree, x: i32, y: i32, fit: Fit) void {

    var children = tree.children.iterator(.forward);

    while (children.next()) |node| switch (node.type) {

        .buffer => {

            const buffer = wlr.SceneBuffer.fromNode(node);
            const surface = (wlr.SceneSurface.tryFromBuffer(buffer) orelse continue).surface;

            const all = wlr.Box{

                .x = x,
                .y = y,
                .width = @min(surface.current.width, far),
                .height = @min(surface.current.height, far),

            };

            var seen: wlr.Box = undefined;
            if (!seen.intersection(&all, &fit.clip)) continue;

            const spot = Spot.of(seen, fit);

            node.setPosition(spot.x - fit.x(x), spot.y - fit.y(y));
            spot.show(buffer, seen, fit);

        },
        .tree => {

            const child = wlr.SceneTree.fromNode(node);
            const at = (offset(child) orelse continue).current;

            const left = std.math.clamp(x +| at.x, -far, far);
            const top = std.math.clamp(y +| at.y, -far, far);

            node.setPosition(fit.x(left) - fit.x(x), fit.y(top) - fit.y(y));
            place(child, left, top, fit);

        },
        else => {},

    };

}

/// The subsurface whose tree this is.
fn offset(tree: *wlr.SceneTree) ?*wlr.Subsurface {

    var children = tree.children.iterator(.forward);

    while (children.next()) |node| {

        if (node.type != .buffer) continue;

        const surface = wlr.SceneSurface.tryFromBuffer(wlr.SceneBuffer.fromNode(node)) orelse continue;

        return wlr.Subsurface.tryFromWlrSurface(surface.surface);

    }

    return null;

}

/// Where part of the content lands, relative to the clip's corner.
const Spot = struct {

    x: i32,
    y: i32,
    width: i32,
    height: i32,

    fn of(box: wlr.Box, fit: Fit) Spot {

        const left = fit.x(box.x);
        const top = fit.y(box.y);

        // Sizes come from edges, so that neighbouring surfaces still meet.
        return .{

            .x = left,
            .y = top,
            .width = @max(fit.x(box.x + box.width) - left, 1),
            .height = @max(fit.y(box.y + box.height) - top, 1),

        };

    }

    /// Draws `buffer` here, rounded where `box` reaches a corner of the clip.
    fn show(self: Spot, buffer: *wlr.SceneBuffer, box: wlr.Box, fit: Fit) void {

        const left = box.x == fit.clip.x;
        const top = box.y == fit.clip.y;
        const right = box.x + box.width == fit.clip.x + fit.clip.width;
        const bottom = box.y + box.height == fit.clip.y + fit.clip.height;

        buffer.setDestSize(self.width, self.height);
        buffer.setOpacity(@floatCast(fit.opacity));

        fx.setBufferCorners(buffer, .{

            .top_left = if (left and top) fit.corners.top_left else 0,
            .top_right = if (right and top) fit.corners.top_right else 0,
            .bottom_right = if (right and bottom) fit.corners.bottom_right else 0,
            .bottom_left = if (left and bottom) fit.corners.bottom_left else 0,

        });

    }

};

/// The last picture of an app whose surfaces are gone, kept while its window closes.
pub const Still = struct {

    tree: *wlr.SceneTree,
    pieces: std.ArrayList(Piece) = .empty,

    const Piece = struct {

        buffer: *wlr.SceneBuffer,
        box: wlr.Box,

    };

    /// Copies what `source` shows into `parent`. `source` must be at rest.
    pub fn take(parent: *wlr.SceneTree, source: *wlr.SceneTree) !Still {

        const tree = try parent.createSceneTree();

        var self = Still{ .tree = tree };

        source.node.forEachBuffer(*Still, copy, &self);

        return self;

    }

    pub fn deinit(self: *Still) void {

        self.pieces.deinit(gpa);

    }

    fn copy(buffer: *wlr.SceneBuffer, x: c_int, y: c_int, self: *Still) void {

        const shown = buffer.buffer orelse return;
        const piece = self.tree.createSceneBuffer(shown) catch return;

        piece.setSourceBox(&buffer.src_box);
        piece.setTransform(buffer.transform);

        self.pieces.append(gpa, .{

            .buffer = piece,
            .box = .{

                .x = x,
                .y = y,
                .width = buffer.dst_width,
                .height = buffer.dst_height,

            },

        }) catch piece.node.destroy();

    }

    /// Draws the picture as `fit` says, with its top left corner at `left` and `top`.
    pub fn arrange(self: *const Still, left: i32, top: i32, fit: Fit) void {

        self.tree.node.setPosition(left, top);

        for (self.pieces.items) |piece| {

            const spot = Spot.of(piece.box, fit);

            piece.buffer.node.setPosition(spot.x, spot.y);
            spot.show(piece.buffer, piece.box, fit);

        }

    }

};

/// How far `value` lies past `from` once stretched.
fn stretched(value: i32, from: i32, by: f64) i32 {

    const length = (@as(f64, @floatFromInt(value)) - @as(f64, @floatFromInt(from))) * by;

    return @intFromFloat(@round(std.math.clamp(length, -far, far)));

}
