//! Animation: how a window looks at one moment, and its way from one look to another.

const std = @import("std");

/// Milliseconds each change takes.
pub const open = 160;
pub const close = 140;
pub const resize = 180;
pub const minimize = 220;
pub const workspace = 200;
pub const guide = 130;

/// How small windows start as they open and end as they close.
pub const open_scale = 0.94;
pub const close_scale = 0.96;

/// How small a minimized window gets.
pub const minimize_scale = 0.2;

/// How far windows slide as their workspace comes or goes.
pub const slide = 80;

/// A frame of `width` by `height`, drawn `scale` times that size with its top left corner at `x` and `y`.
pub const Look = struct {

    x: f64,
    y: f64,
    width: f64,
    height: f64,

    scale: f64 = 1,
    opacity: f64 = 1,

    /// The same frame scaled about its centre.
    pub fn zoomed(self: Look, scale: f64) Look {

        var look = self;

        look.scale = self.scale * scale;
        look.x += self.width * (self.scale - look.scale) / 2;
        look.y += self.height * (self.scale - look.scale) / 2;

        return look;

    }

    /// The same frame shrunk by `scale` and centred on a point.
    pub fn shrunk(self: Look, scale: f64, x: f64, y: f64) Look {

        var look = self;

        look.scale = scale;
        look.x = x - self.width * scale / 2;
        look.y = y - self.height * scale / 2;

        return look;

    }

    pub fn moved(self: Look, x: f64, y: f64) Look {

        var look = self;

        look.x += x;
        look.y += y;

        return look;

    }

    pub fn faded(self: Look, opacity: f64) Look {

        var look = self;

        look.opacity = opacity;

        return look;

    }

    pub fn mix(from: Look, to: Look, t: f64) Look {

        var look: Look = undefined;

        inline for (comptime std.meta.fieldNames(Look)) |name| @field(look, name) = std.math.lerp(@field(from, name), @field(to, name), t);

        return look;

    }

};

/// A change under way since `start`, in milliseconds.
pub const Transition = struct {

    from: Look,

    /// Where it ends, or null for wherever the window rests by then.
    to: ?Look = null,

    start: i64,
    length: i64,

    /// The look `now`, for a window at rest at `rest`.
    pub fn look(self: Transition, rest: Look, now: i64) Look {

        return self.from.mix(self.to orelse rest, ease(self.progress(now)));

    }

    pub fn done(self: Transition, now: i64) bool {

        return self.progress(now) >= 1;

    }

    fn progress(self: Transition, now: i64) f64 {

        const passed: f64 = @floatFromInt(@max(now - self.start, 0));

        return @min(passed / @as(f64, @floatFromInt(self.length)), 1);

    }

};

/// Quick to start and gentle to settle, so that motion follows input at once.
fn ease(t: f64) f64 {

    return 1 - std.math.pow(f64, 1 - t, 3);

}

const base = Look{

    .x = 100,
    .y = 50,
    .width = 400,
    .height = 200,

};

test "zooming keeps the centre" {

    const look = base.zoomed(0.5);

    try std.testing.expectEqual(300, look.x + look.width * look.scale / 2);
    try std.testing.expectEqual(150, look.y + look.height * look.scale / 2);

}

test "shrinking centres on the point" {

    const look = base.shrunk(0.25, 640, 780);

    try std.testing.expectEqual(640, look.x + look.width * look.scale / 2);
    try std.testing.expectEqual(780, look.y + look.height * look.scale / 2);

}

test "a transition starts at once, never overshoots, and ends at rest" {

    const transition = Transition{

        .from = base.faded(0),
        .start = 1000,
        .length = 200,

    };

    const rest = base.moved(50, 0);

    try std.testing.expectEqual(base.faded(0), transition.look(rest, 900));
    try std.testing.expect(transition.look(rest, 1050).opacity > 0.5);
    try std.testing.expect(!transition.done(1199));
    try std.testing.expect(transition.done(1200));
    try std.testing.expectEqual(rest, transition.look(rest, 5000));

    var last: f64 = 0;
    var now: i64 = 1000;

    while (now <= 1200) : (now += 10) {

        const opacity = transition.look(rest, now).opacity;

        try std.testing.expect(opacity >= last and opacity <= 1);
        last = opacity;

    }

}
