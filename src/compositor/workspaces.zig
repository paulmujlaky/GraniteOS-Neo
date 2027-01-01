//! Workspaces: a row that always ends in one empty workspace. Others close once they are empty and out of sight.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Workspace = struct {

    /// How many windows it holds.
    windows: usize = 0,

};

pub const Workspaces = struct {

    gpa: Allocator,
    row: std.ArrayList(*Workspace) = .empty,
    current: *Workspace,

    pub fn init(gpa: Allocator) !Workspaces {

        const first = try gpa.create(Workspace);
        first.* = .{};

        var self = Workspaces{

            .gpa = gpa,
            .current = first,

        };

        try self.row.append(gpa, first);

        return self;

    }

    pub fn deinit(self: *Workspaces) void {

        for (self.row.items) |workspace| self.gpa.destroy(workspace);

        self.row.deinit(self.gpa);

    }

    /// The workspace `offset` places along from the current one, or null past either end.
    pub fn neighbour(self: *const Workspaces, offset: isize) ?*Workspace {

        const at = @as(isize, @intCast(self.index(self.current))) + offset;

        return if (at >= 0 and at < self.row.items.len) self.row.items[@intCast(at)] else null;

    }

    /// Where `workspace` is in the row.
    pub fn index(self: *const Workspaces, workspace: *const Workspace) usize {

        return std.mem.indexOfScalar(*Workspace, self.row.items, @constCast(workspace)).?;

    }

    /// Restores the row after a window comes or goes, or the current workspace changes.
    pub fn tidy(self: *Workspaces) void {

        var at = self.row.items.len;

        while (at > 0) {

            at -= 1;

            const workspace = self.row.items[at];

            if (workspace.windows > 0 or workspace == self.current) continue;

            // The last place is free for an empty one, unless the one before it is already empty.
            const last = at == self.row.items.len - 1;
            if (last and at > 0 and self.row.items[at - 1].windows > 0) continue;

            _ = self.row.orderedRemove(at);
            self.gpa.destroy(workspace);

        }

        if (self.row.items[self.row.items.len - 1].windows == 0) return;

        // Without memory for another, the row ends in a full one until the next try.
        const fresh = self.gpa.create(Workspace) catch return;
        fresh.* = .{};

        self.row.append(self.gpa, fresh) catch self.gpa.destroy(fresh);

    }

};

fn expectRow(spaces: *const Workspaces, windows: []const usize) !void {

    try std.testing.expectEqual(windows.len, spaces.row.items.len);

    for (windows, spaces.row.items) |count, workspace| try std.testing.expectEqual(count, workspace.windows);

}

test "one empty workspace always ends the row" {

    var spaces = try Workspaces.init(std.testing.allocator);
    defer spaces.deinit();

    spaces.tidy();
    try expectRow(&spaces, &.{0});

    spaces.current.windows = 1;
    spaces.tidy();
    try expectRow(&spaces, &.{ 1, 0 });

    spaces.current = spaces.neighbour(1).?;
    spaces.tidy();
    try expectRow(&spaces, &.{ 1, 0 });
    try std.testing.expectEqual(null, spaces.neighbour(1));

    spaces.current.windows = 2;
    spaces.tidy();
    try expectRow(&spaces, &.{ 1, 2, 0 });

}

test "empty workspaces close once out of sight" {

    var spaces = try Workspaces.init(std.testing.allocator);
    defer spaces.deinit();

    for (0..3) |_| {

        spaces.current.windows = 1;
        spaces.tidy();
        spaces.current = spaces.neighbour(1).?;

    }

    try expectRow(&spaces, &.{ 1, 1, 1, 0 });

    // The middle one empties while in view, and stays until left.
    spaces.current = spaces.neighbour(-2).?;
    spaces.current.windows = 0;
    spaces.tidy();
    try expectRow(&spaces, &.{ 1, 0, 1, 0 });

    spaces.current = spaces.neighbour(1).?;
    spaces.tidy();
    try expectRow(&spaces, &.{ 1, 1, 0 });
    try std.testing.expectEqual(1, spaces.index(spaces.current));

}

test "an emptied workspace at the end takes the spare one's place" {

    var spaces = try Workspaces.init(std.testing.allocator);
    defer spaces.deinit();

    spaces.current.windows = 1;
    spaces.tidy();
    spaces.current.windows = 0;
    spaces.tidy();

    try expectRow(&spaces, &.{0});

}
