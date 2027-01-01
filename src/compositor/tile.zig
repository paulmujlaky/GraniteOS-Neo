//! Snapping: the parts of a display a window can fill, and how the pointer and the arrow keys reach them.

const std = @import("std");

/// How near a display's edge a drag snaps, and how far along the edge from a corner it takes a quarter.
const near = 4;
const corner = 120;

pub const Arrow = enum {

    left,
    right,
    up,
    down,

};

/// An area in layout coordinates.
pub const Area = struct {

    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,

    pub fn contains(self: Area, x: f64, y: f64) bool {

        return x >= float(self.x) and y >= float(self.y) and x < float(self.right()) and y < float(self.bottom());

    }

    pub fn right(self: Area) i32 {

        return self.x + self.width;

    }

    pub fn bottom(self: Area) i32 {

        return self.y + self.height;

    }

    pub fn grown(self: Area, amount: i32) Area {

        return .{

            .x = self.x - amount,
            .y = self.y - amount,
            .width = self.width + 2 * amount,
            .height = self.height + 2 * amount,

        };

    }

    /// Moved, and shrunk if it must be, to lie inside `bounds`.
    pub fn within(self: Area, bounds: Area) Area {

        const width = @min(self.width, bounds.width);
        const height = @min(self.height, bounds.height);

        return .{

            .x = std.math.clamp(self.x, bounds.x, bounds.right() - width),
            .y = std.math.clamp(self.y, bounds.y, bounds.bottom() - height),
            .width = width,
            .height = height,

        };

    }

};

pub const Tile = enum {

    free,
    full,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,

    /// The part of `work` this covers. Halves meet exactly, whatever the size.
    pub fn zone(self: Tile, work: Area) Area {

        const half = @divFloor(work.width, 2);
        const middle = @divFloor(work.height, 2);

        var area = work;

        switch (self) {

            .left, .top_left, .bottom_left => area.width = half,
            .right, .top_right, .bottom_right => {

                area.x += half;
                area.width -= half;

            },
            .free, .full => {},

        }

        switch (self) {

            .top_left, .top_right => area.height = middle,
            .bottom_left, .bottom_right => {

                area.y += middle;
                area.height -= middle;

            },
            else => {},

        }

        return area;

    }

    /// What an arrow key does to a window snapped like this.
    pub fn step(self: Tile, arrow: Arrow) Step {

        return switch (arrow) {

            .left => switch (self) {

                .free, .full => .{ .tile = .left },
                .right => .{ .tile = .free },
                .top_right => .{ .tile = .top_left },
                .bottom_right => .{ .tile = .bottom_left },
                .left => .{ .cross = .right },
                .top_left => .{ .cross = .top_right },
                .bottom_left => .{ .cross = .bottom_right },

            },
            .right => switch (self) {

                .free, .full => .{ .tile = .right },
                .left => .{ .tile = .free },
                .top_left => .{ .tile = .top_right },
                .bottom_left => .{ .tile = .bottom_right },
                .right => .{ .cross = .left },
                .top_right => .{ .cross = .top_left },
                .bottom_right => .{ .cross = .bottom_left },

            },
            .up => switch (self) {

                .free, .full, .top_left, .top_right => .{ .tile = .full },
                .left => .{ .tile = .top_left },
                .right => .{ .tile = .top_right },
                .bottom_left => .{ .tile = .left },
                .bottom_right => .{ .tile = .right },

            },
            .down => switch (self) {

                .full => .{ .tile = .free },
                .left => .{ .tile = .bottom_left },
                .right => .{ .tile = .bottom_right },
                .top_left => .{ .tile = .left },
                .top_right => .{ .tile = .right },
                .free, .bottom_left, .bottom_right => .minimize,

            },

        };

    }

};

pub const Step = union(enum) {

    tile: Tile,

    /// Onto the next display that way, snapped like this. With no display there, nothing happens.
    cross: Tile,
    minimize,

};

/// Where a window dragged to a point of a display snaps.
pub fn aim(display: Area, x: f64, y: f64) Tile {

    const top = y - float(display.y);
    const bottom = float(display.bottom()) - y;
    const left = x - float(display.x) < near;
    const right = float(display.right()) - x <= near;

    if (left or right) {

        if (top < corner) return if (left) .top_left else .top_right;
        if (bottom <= corner) return if (left) .bottom_left else .bottom_right;

        return if (left) .left else .right;

    }

    return if (top < near) .full else .free;

}

pub fn float(value: i32) f64 {

    return @floatFromInt(value);

}

test "halves and quarters cover an odd display exactly" {

    const work = Area{

        .x = 10,
        .y = 20,
        .width = 1367,
        .height = 769,

    };

    const left = Tile.left.zone(work);
    const right = Tile.right.zone(work);

    try std.testing.expectEqual(left.right(), right.x);
    try std.testing.expectEqual(work.right(), right.right());
    try std.testing.expectEqual(work.height, left.height);

    var total: i32 = 0;

    for ([_]Tile{ .top_left, .top_right, .bottom_left, .bottom_right }) |tile| {

        const area = tile.zone(work);

        total += area.width * area.height;

    }

    try std.testing.expectEqual(work.width * work.height, total);
    try std.testing.expectEqual(work, Tile.full.zone(work));

}

test "arrow keys reach every tile and lead back" {

    const Case = struct { Tile, Arrow, Step };

    for ([_]Case{

        .{ .free, .left, .{ .tile = .left } },
        .{ .left, .up, .{ .tile = .top_left } },
        .{ .top_left, .right, .{ .tile = .top_right } },
        .{ .top_right, .down, .{ .tile = .right } },
        .{ .right, .down, .{ .tile = .bottom_right } },
        .{ .bottom_right, .left, .{ .tile = .bottom_left } },
        .{ .bottom_left, .up, .{ .tile = .left } },
        .{ .left, .right, .{ .tile = .free } },
        .{ .left, .left, .{ .cross = .right } },
        .{ .free, .up, .{ .tile = .full } },
        .{ .full, .down, .{ .tile = .free } },
        .{ .free, .down, .minimize },

    }) |case| try std.testing.expectEqual(case[2], case[0].step(case[1]));

}

test "dragging to edges and corners" {

    const display = Area{

        .x = 1920,
        .width = 1920,
        .height = 1080,

    };

    try std.testing.expectEqual(.full, aim(display, 2800, 0));
    try std.testing.expectEqual(.left, aim(display, 1920, 540));
    try std.testing.expectEqual(.right, aim(display, 3839, 540));
    try std.testing.expectEqual(.top_left, aim(display, 1920, 0));
    try std.testing.expectEqual(.bottom_right, aim(display, 3839, 1079));
    try std.testing.expectEqual(.free, aim(display, 2800, 540));
    try std.testing.expectEqual(.free, aim(display, 2800, 1079));

}

test "an area is kept within bounds" {

    const bounds = Area{

        .width = 800,
        .height = 600,

    };

    const area = (Area{

        .x = 700,
        .y = -50,
        .width = 300,
        .height = 900,

    }).within(bounds);

    try std.testing.expectEqual(Area{

        .x = 500,
        .y = 0,
        .width = 300,
        .height = 600,

    }, area);

}
