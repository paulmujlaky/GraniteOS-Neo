//! Text and icons, drawn once into buffers the scene shows. Each is drawn for the scale of its display, so it stays sharp.

const std = @import("std");

const theme = @import("theme.zig");

const c = @import("drawing");
const wlr = @import("wlroots");

const gpa = std.heap.c_allocator;

pub const Icon = enum {

    minimize,
    maximize,
    close,

};

/// A drawing and its size in layout coordinates. The caller drops the buffer once the scene holds it.
pub const Picture = struct {

    buffer: *wlr.Buffer,
    width: i32,
    height: i32,

    /// Whether text was cut short to fit.
    cut: bool = false,

};

/// A buffer over a Cairo image.
const Image = struct {

    base: wlr.Buffer,
    surface: *c.cairo_surface_t,

    const impl = wlr.Buffer.Impl{

        .destroy = destroy,
        .get_dmabuf = null,
        .get_shm = null,
        .begin_data_ptr_access = begin,
        .end_data_ptr_access = end,

    };

    extern fn wlr_buffer_finish(buffer: *wlr.Buffer) void;

    /// Takes over `surface`.
    fn create(surface: *c.cairo_surface_t) !*wlr.Buffer {

        errdefer c.cairo_surface_destroy(surface);

        const image = try gpa.create(Image);
        image.surface = surface;

        c.cairo_surface_flush(surface);
        image.base.init(&impl, c.cairo_image_surface_get_width(surface), c.cairo_image_surface_get_height(surface));

        return &image.base;

    }

    fn destroy(buffer: *wlr.Buffer) callconv(.c) void {

        const image: *Image = @fieldParentPtr("base", buffer);

        wlr_buffer_finish(buffer);
        c.cairo_surface_destroy(image.surface);
        gpa.destroy(image);

    }

    fn begin(buffer: *wlr.Buffer, flags: u32, data: **anyopaque, format: *u32, stride: *usize) callconv(.c) bool {

        if (flags & wlr.Buffer.data_ptr_access_flag.write != 0) return false;

        const image: *Image = @fieldParentPtr("base", buffer);

        data.* = c.cairo_image_surface_get_data(image.surface) orelse return false;
        format.* = argb8888;
        stride.* = @intCast(c.cairo_image_surface_get_stride(image.surface));

        return true;

    }

    fn end(_: *wlr.Buffer) callconv(.c) void {}

};

/// "AR24", the DRM name for Cairo's 32-bit format.
const argb8888 = 0x34325241;

/// Draws one line of `string`, at most `limit` wide.
pub fn text(string: [*:0]const u8, color: theme.Color, scale: f32, limit: i32) !Picture {

    const measure = try surfaceOf(1, 1);
    defer c.cairo_surface_destroy(measure);

    const ruler = c.cairo_create(measure).?;
    defer c.cairo_destroy(ruler);

    const layout = c.pango_cairo_create_layout(ruler) orelse return error.OutOfMemory;
    defer c.g_object_unref(layout);

    const font = c.pango_font_description_new() orelse return error.OutOfMemory;
    defer c.pango_font_description_free(font);

    c.pango_font_description_set_family_static(font, theme.font);
    c.pango_font_description_set_absolute_size(font, theme.font_size * scale * c.PANGO_SCALE);

    c.pango_layout_set_font_description(layout, font);
    c.pango_layout_set_single_paragraph_mode(layout, 1);
    c.pango_layout_set_ellipsize(layout, c.PANGO_ELLIPSIZE_END);
    c.pango_layout_set_width(layout, pixels(limit, scale) * c.PANGO_SCALE);
    c.pango_layout_set_text(layout, string, -1);

    var wide: c_int = 0;
    var tall: c_int = 0;
    c.pango_layout_get_pixel_size(layout, &wide, &tall);

    var picture = Picture{

        .buffer = undefined,
        .width = @max(units(wide, scale), 1),
        .height = @max(units(tall, scale), 1),
        .cut = c.pango_layout_is_ellipsized(layout) != 0,

    };

    const surface = try surfaceOf(pixels(picture.width, scale), pixels(picture.height, scale));

    {

        const pen = c.cairo_create(surface).?;
        defer c.cairo_destroy(pen);

        ink(pen, color);
        c.pango_cairo_show_layout(pen, layout);

    }

    picture.buffer = try Image.create(surface);

    return picture;

}

/// Draws `which` in thin round strokes.
pub fn icon(which: Icon, color: theme.Color, scale: f32) !Picture {

    const size = pixels(theme.icon, scale);
    const surface = try surfaceOf(size, size);

    {

        const pen = c.cairo_create(surface).?;
        defer c.cairo_destroy(pen);

        const unit = @as(f64, @floatFromInt(size)) / theme.icon;

        c.cairo_scale(pen, unit, unit);
        c.cairo_set_line_width(pen, 1.1);
        c.cairo_set_line_cap(pen, c.CAIRO_LINE_CAP_ROUND);
        c.cairo_set_line_join(pen, c.CAIRO_LINE_JOIN_ROUND);
        ink(pen, color);

        switch (which) {

            .minimize => {

                c.cairo_move_to(pen, 3.5, 8.5);
                c.cairo_line_to(pen, 12.5, 8.5);

            },
            .maximize => c.cairo_rectangle(pen, 3.5, 3.5, 9, 9),
            .close => {

                c.cairo_move_to(pen, 3.5, 3.5);
                c.cairo_line_to(pen, 12.5, 12.5);
                c.cairo_move_to(pen, 12.5, 3.5);
                c.cairo_line_to(pen, 3.5, 12.5);

            },

        }

        c.cairo_stroke(pen);

    }

    return .{

        .buffer = try Image.create(surface),
        .width = theme.icon,
        .height = theme.icon,

    };

}

fn surfaceOf(width: c_int, height: c_int) !*c.cairo_surface_t {

    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width, height).?;

    if (c.cairo_surface_status(surface) == c.CAIRO_STATUS_SUCCESS) return surface;

    c.cairo_surface_destroy(surface);

    return error.OutOfMemory;

}

fn ink(pen: *c.cairo_t, color: theme.Color) void {

    c.cairo_set_source_rgba(pen, color[0], color[1], color[2], color[3]);

}

/// Layout units as display pixels at `scale`.
fn pixels(length: i32, scale: f32) c_int {

    return @intFromFloat(@round(@as(f32, @floatFromInt(length)) * scale));

}

/// Display pixels as the layout units that hold them at `scale`.
fn units(length: c_int, scale: f32) i32 {

    return @intFromFloat(@ceil(@as(f32, @floatFromInt(length)) / scale));

}
