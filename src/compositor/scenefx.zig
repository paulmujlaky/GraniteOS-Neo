//! What SceneFX adds to the wlroots scene: shadows, blur, and rounded corners. The wlroots bindings cover the rest, since SceneFX keeps
//! the layout of everything they name.

const wlr = @import("wlroots");

/// Corner radii, clockwise from the top left.
pub const Corners = extern struct {

    top_left: u16 = 0,
    top_right: u16 = 0,
    bottom_right: u16 = 0,
    bottom_left: u16 = 0,

    pub fn all(radius: i32) Corners {

        const size = clamp(radius);

        return .{

            .top_left = size,
            .top_right = size,
            .bottom_right = size,
            .bottom_left = size,

        };

    }

    pub fn top(radius: i32) Corners {

        return .{

            .top_left = clamp(radius),
            .top_right = clamp(radius),

        };

    }

    pub fn clamp(radius: i32) u16 {

        return @intCast(@max(0, @min(radius, 0xffff)));

    }

};

/// A part left out of a rectangle or a shadow, relative to its node.
pub const Hole = extern struct {

    area: wlr.Box,
    corners: Corners = .{},

};

pub const Shadow = extern struct {

    node: wlr.SceneNode,

    extern fn wlr_scene_shadow_create(parent: *wlr.SceneTree, width: c_int, height: c_int, radius: c_int, sigma: f32, color: *const [4]f32) ?*Shadow;
    pub fn create(parent: *wlr.SceneTree) !*Shadow {

        return wlr_scene_shadow_create(parent, 1, 1, 0, 1, &.{ 0, 0, 0, 0 }) orelse error.OutOfMemory;

    }

    extern fn wlr_scene_shadow_set_size(shadow: *Shadow, width: c_int, height: c_int) void;
    pub const setSize = wlr_scene_shadow_set_size;

    extern fn wlr_scene_shadow_set_corner_radius(shadow: *Shadow, radius: c_int) void;
    pub const setRadius = wlr_scene_shadow_set_corner_radius;

    extern fn wlr_scene_shadow_set_blur_sigma(shadow: *Shadow, sigma: f32) void;
    pub const setSigma = wlr_scene_shadow_set_blur_sigma;

    extern fn wlr_scene_shadow_set_color(shadow: *Shadow, color: *const [4]f32) void;
    pub const setColor = wlr_scene_shadow_set_color;

    extern fn wlr_scene_shadow_set_clipped_region(shadow: *Shadow, hole: Hole) void;
    pub const setHole = wlr_scene_shadow_set_clipped_region;

};

pub const Blur = extern struct {

    node: wlr.SceneNode,

    extern fn wlr_scene_blur_create(parent: *wlr.SceneTree, width: c_int, height: c_int) ?*Blur;
    pub fn create(parent: *wlr.SceneTree) !*Blur {

        return wlr_scene_blur_create(parent, 1, 1) orelse error.OutOfMemory;

    }

    extern fn wlr_scene_blur_set_size(blur: *Blur, width: c_int, height: c_int) void;
    pub const setSize = wlr_scene_blur_set_size;

    extern fn wlr_scene_blur_set_corner_radii(blur: *Blur, corners: Corners) void;
    pub const setCorners = wlr_scene_blur_set_corner_radii;

    extern fn wlr_scene_blur_set_alpha(blur: *Blur, alpha: f32) void;
    pub const setAlpha = wlr_scene_blur_set_alpha;

};

extern fn wlr_scene_rect_set_corner_radii(rect: *wlr.SceneRect, corners: Corners) void;
pub const setRectCorners = wlr_scene_rect_set_corner_radii;

extern fn wlr_scene_rect_set_clipped_region(rect: *wlr.SceneRect, hole: Hole) void;
pub const setRectHole = wlr_scene_rect_set_clipped_region;

extern fn wlr_scene_buffer_set_corner_radii(buffer: *wlr.SceneBuffer, corners: Corners) void;
pub const setBufferCorners = wlr_scene_buffer_set_corner_radii;

extern fn wlr_scene_set_blur_data(scene: *wlr.Scene, passes: c_int, radius: c_int, noise: f32, brightness: f32, contrast: f32, saturation: f32) void;
pub const setBlur = wlr_scene_set_blur_data;

extern fn fx_renderer_create(backend: *wlr.Backend) ?*wlr.Renderer;
pub fn createRenderer(backend: *wlr.Backend) !*wlr.Renderer {

    return fx_renderer_create(backend) orelse error.RendererCreateFailed;

}
