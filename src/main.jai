// TODO:
// - In target mode, rotate camera around the target with mouse
// - Either lerp() the height changes, or find the real triangle height value somehow
//   (get nearest verts, use position modulo to find lerp alpha, something like that)

// Roey / vblanco (original "use modern Vulkan" discussion)
// https://discord.com/channels/661732390355337246/661732390355337249/1576228462677463121

// Dynamic topology (triangles vs. triangle list)
//   (core in 1.3)
//   VkPipelineDynamicStateCreateInfo::pDynamicStates += VK_DYNAMIC_STATE_PRIMITIVE_TOPOLOGY
//   vkCmdSetPrimitiveTopology(TRIANGLE_LIST / TRIANGLE_STRIP)
//   vkCmdSetPrimitiveRestartEnable(cmd, ifx strip then true else false);

// Uniform/storage buffers
//   Buffer Device Address (BDA)
//   Enable bufferDeviceAddress (core in 1.2)
//   Create buffers with VK_BUFFER_USAGE_SHARED_DEVICE_ADDRESS_BIT
//   Query address with vkGetBufferDeviceAddress()
//   Send the u64 ptr to shader via vkCmdPushConstants

// Textures/samplers
//   VK_EXT_descriptor_indexing (core in 1.2)
//   "Bindless" descriptor indexing
//     Use UPDATE_AFTER_BIND | PARTIALLY_BOUND
//     A single desriptor set with unbounded array of textures/samplers (uniform Sampler2D globalTextures[];)
//     Pass uint textureIdx via push constants

DEBUG                     :: true;
DEBUG_MOVEMENT            :: true;
STOP_WHINING              := true;  // sleep(1) in main loop to prevent coil whine
FRAMES_IN_FLIGHT          :: 2;
HEIGHTMAP_CHUNK_MAX_WIDTH :: 512;

//COMMAND_POOL_COUNT    :: FRAMES_IN_FLIGHT * WORKER_THREADS * ACTIVE_QUEUE_FAMILIES;

debug_callback_handle: VkDebugReportCallbackEXT;

window: Window_Type;
window_size := VkExtent2D.{ 1600, 900 };

instance: VkInstance;
surface: VkSurfaceKHR;
physical_device: VkPhysicalDevice;
physical_device_properties: VkPhysicalDeviceProperties;
device: VkDevice;

transfer_queue_family_index: u32;
render_queue_family_index: u32;
transfer_queue: VkQueue;
render_queue: VkQueue;
sampler: VkSampler;

MAX_PRESENT_MODE_COUNT :: 6; // At the moment in spec
surface_format: VkSurfaceFormatKHR;
swapchain_images: [] VkImage;
swapchain_image_views: [] VkImageView;
swapchain_extent: VkExtent2D;
swapchain: VkSwapchainKHR;

descriptor_set_layout: VkDescriptorSetLayout;
pipeline_layout: VkPipelineLayout;
render_pass: VkRenderPass;
graphics_pipeline: VkPipeline;

framebuffers: [] VkFramebuffer;

Device_Buffer :: struct {
    size: int;
    buffer: VkBuffer;
    memory: VkDeviceMemory;
}
Mappable_Device_Buffer :: struct {
    size: int;
    buffer: VkBuffer;
    memory: VkDeviceMemory;  // persistent; mapped at creation, unmapped implicitly when freed
    mapped: *void;
}
Image :: struct {
    image: VkImage;
    memory: VkDeviceMemory;
    view: VkImageView;
    format: VkFormat;
}
depth_image: Image;
texture_image_staging: Mappable_Device_Buffer;  // this might need to be [..] in the future if we want to fill multiple images at once
texture_image: Image;
vertex_buffer: Device_Buffer;
vertex_buffer_staging: Mappable_Device_Buffer;
index_buffer: Device_Buffer;
index_buffer_staging: Mappable_Device_Buffer;

descriptor_pool: VkDescriptorPool;
descriptor_sets: [FRAMES_IN_FLIGHT] VkDescriptorSet;

transfer_command_pools: [FRAMES_IN_FLIGHT] VkCommandPool;
transfer_command_buffers: [FRAMES_IN_FLIGHT] VkCommandBuffer;
render_command_pools: [FRAMES_IN_FLIGHT] VkCommandPool;
render_command_buffers: [FRAMES_IN_FLIGHT] VkCommandBuffer;
frame_fences: [FRAMES_IN_FLIGHT] VkFence;
transfer_finished_semaphores: [FRAMES_IN_FLIGHT] VkSemaphore;
image_available_semaphores: [] VkSemaphore;    // array of [swapchain_images.count] semaphores
render_finished_semaphores: [] VkSemaphore;    // array of [swapchain_images.count] semaphores

VEC_X :: Vector3.{ 1, 0, 0 };
VEC_Y :: Vector3.{ 0, 1, 0 };
VEC_Z :: Vector3.{ 0, 0, 1 };

Vertex :: struct {
    position: Vector3;
    color: Vector4;
    uv: Vector2;
    barycentric: Vector3;
};

Buffer_Region_Usage :: enum {
    STATIC;
    DYNAMIC;
    TERRAIN_CHUNKS;
    Count;
}
Buffer_Region :: struct (Element_Type: Type) {
    reset_every_frame: bool;
    offset: int;                 // byte offset in the buffer where this region begins
    storage: [..] Element_Type;  // allocated = region size; count = in use
    dirty: bool;
}
Indexed_Buffer :: struct {
    vertex_regions: [Buffer_Region_Usage.Count] Buffer_Region(Vertex);
    index_regions:  [Buffer_Region_Usage.Count] Buffer_Region(u32);
    topologies:     [Buffer_Region_Usage.Count] VkPrimitiveTopology;
}
// static vertices
//   mesh 1
//   mesh 2
// dynamic vertices
//   mesh 1
//   mesh 2
vertex_data: Indexed_Buffer;

Heightmap :: struct {
    width: int;
    height: int;
    vertices: [..] Vertex;

    y_scale := 0.5; //32.0 / 256.0; //64.0 / 256.0;
    y_shift := -64.0; //16.0;
    xz_scale := 1.0; //8.0;
}
heightmap: Heightmap;

Per_Frame_Data :: struct {
    values: struct {
        window_size: Vector2;
        time: float;
        pad: float;
    };
    model: Matrix4;
    view: Matrix4;
    proj: Matrix4;
}
uniform_buffers: [FRAMES_IN_FLIGHT] Mappable_Device_Buffer;

Camera :: struct {
    position := Vector3.{ 0.0, 2.0, 6.0 };
    forward  := Vector3.{ 0.0,-0.2,-1.0 };
    up       := Vector3.{ 0.0, 1.0, 0.0 };

    target: *Vector3;  // this is stupid, but it's a hack for now. null = free fly

    fov_deg := 70.0;
    speed := 25.0;  // m/s
    velocity: Vector3;
    velocity_target: Vector3;
    drag := 0.9;

    angular_speed := 0.002;
    angular_velocity: Vector3;
}
camera: Camera;

Player :: struct {
    #if DEBUG {
        speed := 150.0; //40.0;
    } else {
        speed := 20.0;
    }
    position := Vector3.{};
    velocity: Vector3;
    drag := 5.0;
}
player: Player;

Input_Cmd :: struct {
    forward, back, left, right, up, down: bool;
    rotate: bool;
}
input_cmd: Input_Cmd;

frame_number := 0;  // only increments when a frame is actually drawn
delta_time: float64;
now: float64;
fps: float;
smooth_fps: float;

main :: () {
    seconds_since_init();  // force timer init
    #if OS == .WINDOWS {
        Windows :: #import "Windows";
        Windows.SetProcessDPIAware();
        Windows.timeBeginPeriod(1);
    }

    random_seed(42);

    executable_path := path_strip_filename(get_path_of_running_executable());
    set_working_directory(executable_path);

    lumberjack_init("log.txt");
    defer lumberjack_deinit();
    context.lumberjack.log_source = "Vulkan";

    window = create_window(window_size.width, window_size.height, "3d");

    #if DEBUG {
        log_available_vulkan_extensions();
        log_available_vulkan_instance_layers();
    }

    if !create_instance() return;
    defer destroy_instance();

    if !create_surface() return;
    defer destroy_surface();

    if !create_device() return;
    defer destroy_device();

    if !create_swapchain_and_image_views() return;
    defer destroy_swapchain_and_image_views();

    if !create_depth_image() return;
    defer destroy_depth_image();

    if !create_render_pass() return;
    defer destroy_render_pass();

    if !create_graphics_pipeline() return;
    defer destroy_graphics_pipeline();

    if !create_framebuffers() return;
    defer destroy_framebuffers();

    if !create_texture_sampler() return;
    defer destroy_texture_sampler();

    if !create_command_pools_and_barriers() return;
    defer destroy_command_pools_and_barriers();

    //------------------------------------------
    // load initial vertex data
    //------------------------------------------
    init(*vertex_data);

    if !load_heightmap_from_image("assets/textures/height.png") return;
    push_static_mesh_data();

    if !transfer_queue_begin(0) return;

    if !create_texture_image("assets/textures/benrath.jpg") return;
    defer destroy_texture_image();

    if !create_vertex_buffer() return;
    defer destroy_vertex_buffer();

    if !create_index_buffer() return;
    defer destroy_index_buffer();

    if !transfer_queue_submit(0, initial_fill=true) return;
    //------------------------------------------

    if !create_uniform_buffers() return;
    defer destroy_uniform_buffers();

    if !create_descriptor_pool_and_sets() return;
    defer destroy_descriptor_pool_and_sets();

    context.lumberjack.log_source = "";

    last_frame_start := seconds_since_init() - 1.0/60.0;
    camera.target = *player.position;

    quit := false;
    while !quit {
        timer := seconds_since_init();
        delta_time = timer - last_frame_start;
        last_frame_start = timer;
        now += delta_time;
        fps = 1.0 / xx delta_time;
        smooth_fps = smooth_fps * 0.99 + fps * 0.01;

        // if frame_number % 100 == 0 {
        //     log("frame: %, elapsed_ms: %, fps: %, smooth_fps: %", frame_number, delta_time * 1000, fps, smooth_fps);
        // }

        update_window_events();
        resizes := get_window_resizes();
        for resizes if it.window == window {
            window_size = { xx it.width, xx it.height };
        }

        for events_this_frame {
            if it.type == {
                case .QUIT; quit = true;
                case .KEYBOARD;
                    if !it.modifier_flags.packed {
                        if it.key_code == {
                            case .ESCAPE; quit = true;
                            case .SPACEBAR; if it.key_pressed then camera.target = ifx camera.target then null else *player.position;
                            case #char "V"; if it.key_pressed then STOP_WHINING = !STOP_WHINING;
                            case #char "W"; input_cmd.forward = xx it.key_pressed;
                            case #char "S"; input_cmd.back    = xx it.key_pressed;
                            case #char "A"; input_cmd.left    = xx it.key_pressed;
                            case #char "D"; input_cmd.right   = xx it.key_pressed;
                            case #char "Q"; input_cmd.down    = xx it.key_pressed;
                            case #char "E"; input_cmd.up      = xx it.key_pressed;
                            case .MOUSE_BUTTON_RIGHT;
                                input_cmd.rotate = xx it.key_pressed;
                                if input_cmd.rotate {
                                    hide_cursor();
                                } else {
                                    show_cursor();
                                }
                        }
                    }
                // TODO: See "Mouse input" @ https://learnopengl.com/Getting-started/Camera
            }
        }

        camera_right := normalize(cross(camera.forward, camera.up));
        if camera.target {
            impulse_dir: Vector3;
            if input_cmd.forward then impulse_dir += camera.forward;
            if input_cmd.back    then impulse_dir -= camera.forward;
            if input_cmd.left    then impulse_dir -= camera_right;
            if input_cmd.right   then impulse_dir += camera_right;
            impulse_dir.y = 0;
            impulse_dir = normalize(impulse_dir);

            player.velocity += impulse_dir * player.speed * delta_time;
            player.velocity *= exp(-player.drag * delta_time);

            target_pos := player.position + player.velocity * delta_time;
            terrain_size_half := Vector2.{ heightmap.width * heightmap.xz_scale, heightmap.height * heightmap.xz_scale }/2;
            target_pos.x = clamp(target_pos.x, -terrain_size_half.y, terrain_size_half.y);
            target_pos.z = clamp(target_pos.z, -terrain_size_half.x, terrain_size_half.x);
            target_pos.y = query_height(player.position);
            camera.position += target_pos - player.position;
            player.position = target_pos;
        } else {
            impulse_dir: Vector3;
            if input_cmd.forward then impulse_dir += camera.forward;
            if input_cmd.back    then impulse_dir -= camera.forward;
            if input_cmd.left    then impulse_dir -= camera_right;
            if input_cmd.right   then impulse_dir += camera_right;
            if input_cmd.down    then impulse_dir -= camera.up;
            if input_cmd.up      then impulse_dir += camera.up;

            camera.velocity_target = normalize(impulse_dir) * camera.speed;
            camera.velocity = lerp(camera.velocity, camera.velocity_target, 1.0 - xx exp(-camera.speed * camera.drag * delta_time));
            camera.position += camera.velocity * delta_time;

            if input_cmd.rotate {
                set_mouse_pointer_position(window_size.width/2, window_size.height/2);

                camera.angular_velocity.x = -mouse_delta_x * camera.angular_speed;
                camera.angular_velocity.y = -mouse_delta_y * camera.angular_speed;

                yaw: Quaternion;
                set_from_axis_and_angle(*yaw, camera.up, camera.angular_velocity.x);
                rotate(*camera.forward, yaw);

                right := cross(camera.forward, camera.up);
                pitch: Quaternion;
                set_from_axis_and_angle(*pitch, right, camera.angular_velocity.y);
                rotate(*camera.forward, pitch);
            }
        }

        // push_quad(.DYNAMIC, {-1.0, 0.1, -1.0},
        //                     { 1.0, 0.1, -1.0},
        //                     { 1.0, 0.1,  1.0},
        //                     {-1.0, 0.1,  1.0},
        //                     {0.7, 0.3, 0.4, 1.0},
        //                     {0.7, 0.3, 0.4, 1.0},
        //                     {0.7, 0.3, 0.4, 1.0},
        //                     {0.7, 0.3, 0.4, 1.0});

        if !window_minimized && window_size.width && window_size.height {
            // log("Frame %", frame_number);
            if !draw_frame(device) break;
            frame_number += 1;
            if STOP_WHINING {
                sleep_milliseconds(1);
            }
        } else {
            sleep_milliseconds(1);  // to save some CPU cycles vs. spin wait
        }

        reset_dynamic_regions(vertex_data);
        reset_temporary_storage();
    }

    // We want this to happen before all the deferred cleanup
    result := vkDeviceWaitIdle(device);
    if result != .SUCCESS {
        log_warning("Device wait idle failed: %. Will try to destroy resources anyway.", result);
    }
}

init :: (vertex_data: *Indexed_Buffer) {
    dont_resize_proc :: (mode: Allocator_Mode, size: int, old_size: int, old_memory: *void, allocator_data: *void) -> *void {
        // The reason we cannot let this resize is because then the GPU buffer will be the wrong size
        // and I'm too lazy to try to figure out how to dynamically recreate those buffers atm.
        log_error("Statically allocated pool tried to resize. Make it bigger!");
        exit(-1);
        return null;
    }
    dont_resize := Allocator.{ proc = dont_resize_proc };

    region_max_verts : [Buffer_Region_Usage.Count] int;
    region_max_verts[Buffer_Region_Usage.STATIC        ] = 1024;
    region_max_verts[Buffer_Region_Usage.DYNAMIC       ] = 1024;
    region_max_verts[Buffer_Region_Usage.TERRAIN_CHUNKS] = (HEIGHTMAP_CHUNK_MAX_WIDTH-1)*(HEIGHTMAP_CHUNK_MAX_WIDTH-1)*2*3;  // 2 triangles per cell, 3 vertices each

    vertex_data.topologies[Buffer_Region_Usage.STATIC        ] = .TRIANGLE_LIST;
    vertex_data.topologies[Buffer_Region_Usage.DYNAMIC       ] = .TRIANGLE_LIST;
    vertex_data.topologies[Buffer_Region_Usage.TERRAIN_CHUNKS] = .TRIANGLE_STRIP;

    log("static max = %", region_max_verts[0]);

    offset := 0;
    for * vertex_data.vertex_regions {
        it.offset = offset;
        array_reserve(*it.storage, region_max_verts[it_index]);
        it.storage.allocator = dont_resize;
        offset += it.storage.allocated;
    }
    offset = 0;
    for * vertex_data.index_regions {
        it.offset = offset;
        array_reserve(*it.storage, region_max_verts[it_index]);
        it.storage.allocator = dont_resize;
        offset += it.storage.allocated;
    }

    vertex_data.vertex_regions[Buffer_Region_Usage.DYNAMIC].reset_every_frame = true;
    vertex_data.index_regions[Buffer_Region_Usage.DYNAMIC].reset_every_frame = true;
}

reset_dynamic_regions :: (buffer: Indexed_Buffer) {
    for buffer.vertex_regions if it.reset_every_frame {
        array_reset_keeping_memory(*it.storage);
    }
    for buffer.index_regions if it.reset_every_frame {
        array_reset_keeping_memory(*it.storage);
    }
}

// push_vertex :: (usage: Buffer_Region_Usage,
//         pos: Vector3,
//         barycentric: Vector3,
//         color: Vector4 = {},
//         // uv: Vector2 = {}
// ) {
//     vertex_region := *vertex_data.vertex_regions[usage];
//     array_add(*vertex_region.storage, {pos, color, {}, barycentric});
//     vertex_region.dirty = true;
// }

// push_index :: (usage: Buffer_Region_Usage, index: u32) {
//     index_region := *vertex_data.index_regions[usage];
//     array_add(*index_region.storage, index);
//     index_region.dirty = true;
// }

push_triangle :: (usage: Buffer_Region_Usage,
        p0: Vector3, p1: Vector3, p2: Vector3,
        c0: Vector4 = {}, c1: Vector4 = {}, c2: Vector4 = {},
        // uv0: Vector2 = { 0, 0 }, uv1: Vector2 = { 1, 0 }, uv2: Vector2 = { 1, 1 }
) {
    vertex_region := *vertex_data.vertex_regions[usage];
    index_region  := *vertex_data.index_regions[usage];

    base_vertex := vertex_region.storage.count;
    array_add(*vertex_region.storage, {p0, c0, {}, {1,0,0}}, {p1, c1, {}, {0,1,0}}, {p2, c2, {}, {0,0,1}});
    vertex_region.dirty = true;

    indices := u32.[0, 1, 2];
    for * indices {
        it.* += xx base_vertex;
    }
    array_add(*index_region.storage, ..indices);
    index_region.dirty = true;
}

push_quad :: (usage: Buffer_Region_Usage,
        p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3,
        c0: Vector4 = {}, c1: Vector4 = {}, c2: Vector4 = {}, c3: Vector4 = {},
        uv0: Vector2 = { 0, 0 }, uv1: Vector2 = { 1, 0 }, uv2: Vector2 = { 1, 1 }, uv3: Vector2 = { 0, 1 }
) {
    vertex_region := *vertex_data.vertex_regions[usage];
    index_region  := *vertex_data.index_regions[usage];

    base_vertex := vertex_region.storage.count;
    array_add(*vertex_region.storage, {p0, c0, uv0, {}}, {p1, c1, uv1, {}}, {p2, c2, uv2, {}}, {p3, c3, uv3, {}});
    vertex_region.dirty = true;

    indices := u32.[0, 1, 2, 2, 3, 0];
    for * indices {
        it.* += xx base_vertex;
    }
    array_add(*index_region.storage, ..indices);
    index_region.dirty = true;
}

push_quad :: (usage: Buffer_Region_Usage, top_left: Vector3, extent1: Vector3, extent2: Vector3, color: Vector4) {
    push_quad(usage,
        top_left,
        top_left + extent1,
        top_left + extent1 + extent2,
        top_left + extent2,
        color, color, color, color);
}

push_quad :: (usage: Buffer_Region_Usage, top_left: Vector3, size: Vector2, color: Vector4) {
    push_quad(usage,
        top_left,
        top_left + {      0, size.y, 0 },
        top_left + { size.x, size.y, 0 },
        top_left + { size.x,      0, 0 },
        color, color, color, color);
}

push_cube :: (usage: Buffer_Region_Usage, bottom_center: Vector3, extents: Vector3, color: Vector4) {
    top_lefts: [6] Vector3;
    top_lefts[0] = bottom_center + { extents.x/2, extents.y, extents.z/2};  // right
    top_lefts[1] = bottom_center + { extents.x/2, extents.y,-extents.z/2};  // back
    top_lefts[2] = bottom_center + {-extents.x/2, extents.y,-extents.z/2};  // left
    top_lefts[3] = bottom_center + {-extents.x/2, extents.y, extents.z/2};  // front
    top_lefts[4] = bottom_center + {-extents.x/2, extents.y,-extents.z/2};  // top
    top_lefts[5] = bottom_center + {-extents.x/2,         0, extents.z/2};  // bottom
    push_quad(usage, top_lefts[0], -VEC_Z * extents.z, -VEC_Y * extents.y, {1, 0, 0, 1});  // right  (red)
    push_quad(usage, top_lefts[1], -VEC_X * extents.x, -VEC_Y * extents.y, {0, 1, 0, 1});  // back   (green)
    push_quad(usage, top_lefts[2],  VEC_Z * extents.z, -VEC_Y * extents.y, {0, 0, 1, 1});  // left   (blue)
    push_quad(usage, top_lefts[3],  VEC_X * extents.x, -VEC_Y * extents.y, {1, 1, 0, 1});  // front  (yellow)
    push_quad(usage, top_lefts[4],  VEC_X * extents.x,  VEC_Z * extents.z, {1, 0, 1, 1});  // top    (magenta)
    push_quad(usage, top_lefts[5],  VEC_X * extents.x, -VEC_Z * extents.z, {0, 1, 1, 1});  // bottom (cyan)
}

push_static_mesh_data :: () {
    // X-axis
    push_quad(.STATIC, {  0.0,  0.01,  0.01 },
                       {  1.0,  0.01,  0.01 },
                       {  1.0, -0.01,  0.01 },
                       {  0.0, -0.01,  0.01 },
                       #run srgb({0.2, 0.2, 0.0, 1.0}),
                       #run srgb({1.0, 0.2, 0.0, 1.0}),
                       #run srgb({1.0, 0.2, 0.0, 1.0}),
                       #run srgb({0.2, 0.2, 0.0, 1.0}),
    );
    // Y-axis
    push_quad(.STATIC, { -0.01,  0.0,  0.01 },
                       { -0.01,  1.0,  0.01 },
                       {  0.01,  1.0,  0.01 },
                       {  0.01,  0.0,  0.01 },
                       #run srgb({0.0, 0.2, 0.2, 1.0}),
                       #run srgb({0.0, 1.0, 0.2, 1.0}),
                       #run srgb({0.0, 1.0, 0.2, 1.0}),
                       #run srgb({0.0, 0.2, 0.2, 1.0}),
    );
    // Z-axis
    push_quad(.STATIC, {  0.01,  0.01,  0.0 },
                       {  0.01,  0.01,  1.0 },
                       { -0.01,  0.01,  1.0 },
                       { -0.01,  0.01,  0.0 },
                       #run srgb({0.2, 0.0, 0.2, 1.0}),
                       #run srgb({0.2, 0.0, 1.0, 1.0}),
                       #run srgb({0.2, 0.0, 1.0, 1.0}),
                       #run srgb({0.2, 0.0, 0.2, 1.0}),
    );

    // floor
    push_quad(.STATIC, {-1.0, 0.0, -1.0},
                       { 1.0, 0.0, -1.0},
                       { 1.0, 0.0,  1.0},
                       {-1.0, 0.0,  1.0},
                       #run srgb({1.0, 0.0, 0.0, 1.0}), //{0.1, 0.1, 0.2, 1.0}),
                       #run srgb({0.0, 1.0, 0.0, 1.0}), //{0.1, 0.1, 0.2, 1.0}),
                       #run srgb({0.0, 0.0, 1.0, 1.0}), //{0.1, 0.1, 0.2, 1.0}),
                       #run srgb({1.0, 1.0, 1.0, 1.0}), //{0.1, 0.1, 0.2, 1.0}),
    );

    // big square
    push_quad(.STATIC, {-0.5, 1.0, -0.5},
                       { 0.5, 1.0, -0.5},
                       { 0.5, 0.0, -0.5},
                       {-0.5, 0.0, -0.5},
    );

    // closer small square
    push_quad(.STATIC, {-0.2, 0.5, -0.25},
                       { 0.2, 0.5, -0.25},
                       { 0.2, 0.0, -0.25},
                       {-0.2, 0.0, -0.25},
                       #run srgb({0.9, 0.9, 0.9, 0.3}),
                       #run srgb({0.9, 0.9, 0.9, 0.3}),
                       #run srgb({0.9, 0.9, 0.9, 0.3}),
                       #run srgb({0.9, 0.9, 0.9, 0.3}),
    );

    // build heightmap triangle strips
    {
        vertex_region := *vertex_data.vertex_regions[Buffer_Region_Usage.TERRAIN_CHUNKS];
        index_region := *vertex_data.index_regions[Buffer_Region_Usage.TERRAIN_CHUNKS];

        for heightmap.vertices {
            array_add(*vertex_region.storage, it);
        }
        vertex_region.dirty = true;

        for i: 0..heightmap.height-2 {
            for j: 0..heightmap.width-1 {
                for k: 0..1 {
                    index := j + heightmap.width * (i + k);
                    array_add(*index_region.storage, xx index);
                }
            }
            array_add(*index_region.storage, U32_MAX);
        }
        index_region.dirty = true;

        #if 0 {
            log("heightmap: %", heightmap);
            log("heightmap vertices:");
            for vertex_region.storage {
                log("%, %", it.position.x, it.position.z);
            }
            log("heightmap indices:");
            for index_region.storage {
                log("%", it);
            }
        }
    }
}

push_dynamic_mesh_data :: () {
    #if DEBUG_MOVEMENT {
        // Show player cell on terrain
        cell, remainder := query_map_cell(player.position);
        idx0, idx1, idx2: int;
        if remainder.x + remainder.y < 1.0 {
            // top left triangle of grid cell
            idx0 = xx (cell.y * heightmap.width + cell.x);
            idx1 = xx (cell.y * heightmap.width + cell.x+1);
            idx2 = xx ((cell.y+1) * heightmap.width + cell.x);
        } else {
            // bottom right triangle of grid cell
            idx0 = xx (cell.y * heightmap.width + cell.x+1);
            idx1 = xx ((cell.y+1) * heightmap.width + cell.x);
            idx2 = xx ((cell.y+1) * heightmap.width + cell.x+1);

        }
        pos0 := heightmap.vertices[xx idx0].position;
        pos1 := heightmap.vertices[xx idx1].position;
        pos2 := heightmap.vertices[xx idx2].position;
        push_quad(.DYNAMIC, pos0, {0.3, 0.3}, {1, 0, 0, 1});
        push_quad(.DYNAMIC, pos1, {0.3, 0.3}, {0, 1, 0, 1});
        push_quad(.DYNAMIC, pos2, {0.3, 0.3}, {1, 1, 0, 1});
        push_triangle(.DYNAMIC, pos0, pos1, pos2, {0, 1, 1, 1});
    }

    // Player
    push_cube(.DYNAMIC, player.position, {0.1, 2, 0.1}, {});

    // second floor, dynamic test
    // push_quad(.DYNAMIC, {-1.0, 0.1, -1.0},
    //                     { 1.0, 0.1, -1.0},
    //                     { 1.0, 0.1,  1.0},
    //                     {-1.0, 0.1,  1.0},
    //                     {0.7, 0.3, 0.4, 1.0},
    //                     {0.7, 0.3, 0.4, 1.0},
    //                     {0.7, 0.3, 0.4, 1.0},
    //                     {0.7, 0.3, 0.4, 1.0},);

    // fps squares
    bottom_left := Vector2.{ -0.1, 1.1 };
    cursor := bottom_left;

    smooth_fps_int := smooth_fps.(int);
    smooth_fps_digits := int.[
        smooth_fps_int / 1000 % 10,
        smooth_fps_int / 100 % 10,
        smooth_fps_int / 10 % 10,
        smooth_fps_int / 1 % 10,
    ];
    size := Vector2.{ 0.04, 0.01 };
    spacing := size.y * 0.5;
    for smooth_fps_digits {
        for value_index: 0..it-1 {
            BLUE  :: #run srgb(Vector4.{.4, .7, 1, 1});
            WHITE :: #run srgb(Vector4.{1, 1, 1, 1});
            color := ifx it >= 5 && value_index < 5 then BLUE else WHITE;
            push_quad(.DYNAMIC, {cursor.x, cursor.y, 0}, size, color);
            cursor.y += size.y + spacing;
        }
        cursor.y = bottom_left.y;
        cursor.x += size.x * 1.5;
    }
}

log_fps :: () {
    if frame_number % 100 == 0 {
        builder: String_Builder;

        cell, remainder := query_map_cell(player.position);
        print_to_builder(*builder, "3d - dt: % ms, % fps, elev: % (x: %+%, y: %+%)", delta_time * 1000, smooth_fps, player.position.y, cell.x, remainder.x, cell.y, remainder.y);
        for vertex_data.vertex_regions {
            vtx := it.storage.count;
            idx := vertex_data.index_regions[it_index].storage.count;
            print_to_builder(*builder, ", %: %/%", it_index.(Buffer_Region_Usage), vtx, idx);
        }
        title := builder_to_string(*builder);
        set_window_title(window, title);
    }
    // log("fps split: % -> % % % %", smooth_fps, smooth_fps_thousands, smooth_fps_hundreds, smooth_fps_tens, smooth_fps_ones);
}

// Pass a pointer to intercept if you want to do manual clean-up instead of the macro auto-returning
VK_CHECK :: (result: VkResult, desc := "", intercept: *VkResult = null, loc := #caller_location, call := #caller_code) #expand {
    if result != .SUCCESS {
        // Negative errors in Vulkan are generally non-recoverable.
        // Positive results are status codes (e.g. NOT_READY, TIMEOUT, INCOMPLETE) and should be handled by the application.
        if result > 0 {
            assert(false, "Positive VkResult should have been handled before this!");
        }

        builder: String_Builder;
        print_to_builder(*builder, "% | %:%:% | %",
            result,
            path_filename(loc.fully_pathed_filename), loc.line_number, loc.character_number,
            #run get_code_name(call));
        if desc then print_to_builder(*builder, " // %", desc);
        message := builder_to_string(*builder);
        log_error(message, loc=loc);
        if !intercept {
            return,invoker false;
        }
    }

    if intercept {
        intercept.* = result;
    }
}

error_callback :: (error: s32, description: *u8) #c_call {
    push_context {
        lumberjack_remap_context("Vulkan_Error");
        log_error("Vulkan error %: %", error, to_string(description));
    }
}

debug_callback :: (flags: VkDebugReportFlagsEXT, objType: VkDebugReportObjectTypeEXT, obj: u64,
    location: u64, code: s32, layerPrefix: *u8, msg: *u8, userData: *void) -> VkBool32 #c_call
{
    push_context {
        lumberjack_remap_context("Vulkan_Debug");
        log_flags: Log_Flags;
        if flags & .INFORMATION_BIT_EXT         then log_flags |= .VERBOSE_ONLY;
        if flags & .WARNING_BIT_EXT             then log_flags |= .WARNING;
        if flags & .PERFORMANCE_WARNING_BIT_EXT then log_flags |= .WARNING;
        if flags & .ERROR_BIT_EXT               then log_flags |= .ERROR;
        if flags & .DEBUG_BIT_EXT               then log_flags |= .VERY_VERBOSE_ONLY;
        // TODO: Log more params
        log("\n%\n\n", to_string(msg), flags=log_flags);
    }
    return VK_FALSE;
}

log_available_vulkan_extensions :: () -> bool {
    log("Enumerating instance extensions.");

    result, extensions := vkEnumerateInstanceExtensionProperties(null,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating instance extensions returned INCOMPLETE on second query. Continuing anyway.");
    } else {
        VK_CHECK(result, "vkEnumerateInstanceExtensionProperties");
    }

    log("Found % instance extensions:", extensions.count);
    for extensions {
        log("    % (v%)", to_string(it.extensionName.data), it.specVersion);
    }

    return true;
}

log_available_vulkan_instance_layers :: () -> bool {
    log("Enumerating instance layers.");

    result, instance_layers := vkEnumerateInstanceLayerProperties(,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating instance layers returned INCOMPLETE on second query. Continuing anyway.");
    } else {
        VK_CHECK(result, "vkEnumerateInstanceLayerProperties");
    }

    log("Found % instance layers:", instance_layers.count);
    for instance_layers {
        log("    (spec v.%, impl v.%) % \"%\"", it.specVersion, it.implementationVersion,
            to_string(it.layerName), to_string(it.description));
    }

    return true;
}

create_instance :: () -> bool {
    // Application Info
    app_info := VkApplicationInfo.{
        pApplicationName   = "Vulkan example",
        applicationVersion = VK_MAKE_VERSION(1, 0, 0),
        pEngineName        = "No Engine",
        engineVersion      = VK_MAKE_VERSION(1, 0, 0),
        apiVersion         = VK_API_VERSION_1_3,
    };

    // Create Vulkan Instance
    extensions: [..] *u8;
    extensions.allocator = temp;
    array_add(*extensions, VK_KHR_SURFACE_EXTENSION_NAME.data);
    #if DEBUG {
        array_add(*extensions, VK_EXT_DEBUG_REPORT_EXTENSION_NAME.data);
        array_add(*extensions, VK_EXT_DEBUG_UTILS_EXTENSION_NAME.data);
    }
    #if OS == .WINDOWS {
        array_add(*extensions, VK_KHR_WIN32_SURFACE_EXTENSION_NAME.data);
    } else {
        // TODO: Non-Windows version
        log_error("Unsupported OS: %", OS);
        return false;
    }

    create_info := VkInstanceCreateInfo.{
        pApplicationInfo = *app_info,
        enabledExtensionCount = xx extensions.count,
        ppEnabledExtensionNames = extensions.data,
    };

    result: VkResult;
    #if DEBUG {
        // TODO: Use VK_EXT_debug_utils if supported
        debug_create_info := create_info;
        debug_create_info.enabledLayerCount = 1;
        // debug_create_info.ppEnabledLayerNames = *u8.["VK_LAYER_LUNARG_standard_validation"].data;  // deprecated
        debug_create_info.ppEnabledLayerNames = *u8.["VK_LAYER_KHRONOS_validation"].data;

        result = vkCreateInstance(*debug_create_info, null, *instance);
        if result == .SUCCESS {
            vkCreateDebugReportCallbackEXT = xx vkGetInstanceProcAddr(instance, "vkCreateDebugReportCallbackEXT");
            vkDestroyDebugReportCallbackEXT = xx vkGetInstanceProcAddr(instance, "vkDestroyDebugReportCallbackEXT");

            // TODO: Use VkDebugUtilsMessengerCallbackDataEXT new thing instead of both extensions
            vkCmdBeginDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkCmdBeginDebugUtilsLabelEXT");
            vkCmdEndDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkCmdEndDebugUtilsLabelEXT");
            vkCmdInsertDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkCmdInsertDebugUtilsLabelEXT");
            vkCreateDebugUtilsMessengerEXT = xx vkGetInstanceProcAddr(instance, "vkCreateDebugUtilsMessengerEXT");
            vkDestroyDebugUtilsMessengerEXT = xx vkGetInstanceProcAddr(instance, "vkDestroyDebugUtilsMessengerEXT");
            vkQueueBeginDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkQueueBeginDebugUtilsLabelEXT");
            vkQueueEndDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkQueueEndDebugUtilsLabelEXT");
            vkQueueInsertDebugUtilsLabelEXT = xx vkGetInstanceProcAddr(instance, "vkQueueInsertDebugUtilsLabelEXT");
            vkSetDebugUtilsObjectNameEXT = xx vkGetInstanceProcAddr(instance, "vkSetDebugUtilsObjectNameEXT");
            vkSetDebugUtilsObjectTagEXT = xx vkGetInstanceProcAddr(instance, "vkSetDebugUtilsObjectTagEXT");
            vkSubmitDebugUtilsMessageEXT = xx vkGetInstanceProcAddr(instance, "vkSubmitDebugUtilsMessageEXT");

            if vkCreateDebugReportCallbackEXT {
                debug_callback_create_info := VkDebugReportCallbackCreateInfoEXT.{
                    flags = .ERROR_BIT_EXT
                          | .WARNING_BIT_EXT
                          | .PERFORMANCE_WARNING_BIT_EXT
                          | .INFORMATION_BIT_EXT
                          | .DEBUG_BIT_EXT
                    ,
                    pfnCallback = debug_callback,
                };
                vkCreateDebugReportCallbackEXT(instance, *debug_callback_create_info, null, *debug_callback_handle);
            }
        } else if result == .VK_ERROR_LAYER_NOT_PRESENT {
            log_error("Vulkan debug layer initialization failed: %. Trying non-debug mode.", result);
        }

        if !instance {
            // On failure, try to create a regular, non-debug instance
            result = vkCreateInstance(*create_info, null, *instance);
        }
    } else {
        result = vkCreateInstance(*create_info, null, *instance);
    }

    // TODO: if result == .VK_ERROR_EXTENSION_NOT_PRESENT then call vkEnumerateInstanceExtensionProperties() and compare to report which one does not exist
    // TODO: if result == .VK_ERROR_LAYER_NOT_PRESENT then call vkEnumerateInstanceLayerProperties() and compare to report which one does not exist
    // else:
    VK_CHECK(result, "vkCreateInstance");
    return true;
}

destroy_instance :: () {
    #if DEBUG {
        if debug_callback_handle {
            if vkDestroyDebugReportCallbackEXT {
                vkDestroyDebugReportCallbackEXT(instance, debug_callback_handle, null);
            }
        }
    }
    vkDestroyInstance(instance, null);
    instance = null;
}

create_surface :: () -> bool {
    #if OS == .WINDOWS {
        create_info := VkWin32SurfaceCreateInfoKHR.{
            hinstance = GetModuleHandleW(null),
            hwnd = window,
        };
        VK_CHECK(vkCreateWin32SurfaceKHR(instance, *create_info, null, *surface));
    } else {
        // TODO: Non-Windows version
        log_error("Unsupported OS: %", OS);
        return false;
    }

    return true;
}

destroy_surface :: () {
    vkDestroySurfaceKHR(instance, surface, null);
    surface = null;
}

create_device :: () -> bool {
    log("Enumerating physical devices.");

    result, physical_devices := vkEnumeratePhysicalDevices(instance,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating physical devices returned INCOMPLETE on second query. Continuing anyway.");
    } else {
        VK_CHECK(result, "vkEnumeratePhysicalDevices");
    }

    log("Found % physical device(s).", physical_devices.count);

    // Find a queue family that can present on this device/surface
    for it_physical_device: physical_devices if !physical_device {
        queue_families := vkGetPhysicalDeviceQueueFamilyProperties(it_physical_device,, temp);

        log("Physical device #% supports % queues families:", it_index, queue_families.count);
        for queue_families {
            log("  #%: queueCount = %, queueFlags = %", it_index, it.queueCount, it.queueFlags);
        }

        for queue_families {
            surface_supported := VK_FALSE;
            VK_CHECK(vkGetPhysicalDeviceSurfaceSupportKHR(it_physical_device, xx it_index, surface, *surface_supported));

            if !physical_device && surface_supported && (it.queueFlags & .GRAPHICS_BIT) {
                // Look for a transfer queue on the same device
                transfer_supported := false;
                if it.queueFlags & .TRANSFER_BIT {
                    transfer_queue_family_index = xx it_index;
                    transfer_supported = true;
                } else {
                    for queue_families {
                        if it.queueFlags & .TRANSFER_BIT {
                            transfer_queue_family_index = xx it_index;
                            transfer_supported = true;
                        }
                    }
                }

                if transfer_supported {
                    physical_device = it_physical_device;
                    render_queue_family_index = xx it_index;
                    log("Queue family #% supports transfer. Queue family #% supports present and graphics. Let's use those.", transfer_queue_family_index, render_queue_family_index);
                    break it_physical_device;
                }
            }
        }
    }

    if !physical_device {
        log_error("Failed to find physical device that supports present and graphics.");
        return false;
    }

    vkGetPhysicalDeviceProperties(physical_device, *physical_device_properties);

    physical_device_features_1_1: VkPhysicalDeviceVulkan11Features;
    physical_device_features := VkPhysicalDeviceFeatures2.{
        pNext = *physical_device_features_1_1,
    };
    vkGetPhysicalDeviceFeatures2(physical_device, *physical_device_features);

    log("Physical device features:\n%", physical_device_features.features);

    // Create a logical device and queue
    queue_create_info := VkDeviceQueueCreateInfo.{
        queueFamilyIndex = render_queue_family_index,
        queueCount       = 1,
        pQueuePriorities = float.[1.0].data,
    };

    enabled_extensions := *u8.[VK_KHR_SWAPCHAIN_EXTENSION_NAME.data];

    device_create_info := VkDeviceCreateInfo.{
        queueCreateInfoCount    = 1,
        pQueueCreateInfos       = *queue_create_info,
        enabledLayerCount       = 0,
        ppEnabledLayerNames     = null,
        enabledExtensionCount   = enabled_extensions.count,
        ppEnabledExtensionNames = enabled_extensions.data,
        pEnabledFeatures        = null,  // this field is deprecated in vulkan 1.1, superseded by vkGetPhysicalDeviceFeatures2(), passed via DeviceCreateInfo.pNext
    };

    features_to_use := VkPhysicalDeviceFeatures2.{
        features = VkPhysicalDeviceFeatures.{
            samplerAnisotropy = physical_device_features.features.samplerAnisotropy,
            fillModeNonSolid = physical_device_features.features.fillModeNonSolid,
        },
    };
    device_create_info.pNext = *features_to_use;

    log("shaderDrawParameters support is: %", physical_device_features_1_1.shaderDrawParameters);
    if physical_device_features_1_1.shaderDrawParameters {
        shader_draw_params := VkPhysicalDeviceShaderDrawParametersFeatures.{
            shaderDrawParameters = VK_TRUE,
        };
        features_to_use.pNext = *shader_draw_params;
    }

    VK_CHECK(vkCreateDevice(physical_device, *device_create_info, null, *device));
    vkGetDeviceQueue(device, transfer_queue_family_index, queueIndex=0, *transfer_queue);
    vkGetDeviceQueue(device, render_queue_family_index, queueIndex=0, *render_queue);

    // NOTE: We need a valid device because we can call set_object_name, that's why these are all here.
    set_object_name(instance, "Instance");
    set_object_name(surface, "Surface");
    set_object_name(physical_device, "Physical Device");
    set_object_name(device, "Device");
    set_object_name(transfer_queue, "Transfer Queue");
    set_object_name(render_queue, "Render Queue");
    return true;
}

destroy_device :: () {
    vkDestroyDevice(device, null);
    device = null;
}

create_swapchain_and_image_views :: () -> bool {
    result, surface_formats := vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface,, temp);
    if result != .SUCCESS {
        log_error("Querying physical device surface formats failed: %.", result);
        return false;
    }

    // Highly prefer SRGB
    #if SRGB {
        for surface_formats {
            if it.format == .B8G8R8A8_SRGB && it.colorSpace == .COLOR_SPACE_SRGB_NONLINEAR_KHR {
                surface_format.format = it.format;
            }
        }
        if surface_format.format == .UNDEFINED {
            log_warning("Unable to find B8G8R8A8_SRGB format. Falling back on B8G8R8A8_UNORM. Formats: %", surface_formats);
            surface_format.format = surface_formats[0].format;
        }
    } else {
        surface_format.format = .B8G8R8A8_UNORM;
    }
    log("Surface format is %", surface_format.format);

    // Use mailbox if possible, otherwise FIFO
    present_mode: VkPresentModeKHR = .FIFO_KHR;
    result=, present_modes:= vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface,, temp);

    swapchain_image_count: u32 = 2;
    if result == .SUCCESS {
        for present_modes {
            if it == .MAILBOX_KHR {
                present_mode = .MAILBOX_KHR;
                swapchain_image_count = 3;
                break;
            }
        }
    } else {
        log_warning("Querying physical device surface present modes failed: %. Falling back on FIFO.", result);
    }

    surface_capabilities: VkSurfaceCapabilitiesKHR;
    result = vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface, *surface_capabilities);
    if result == .ERROR_SURFACE_LOST_KHR return false;  // happens sometimes when window is closed
    VK_CHECK(result, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");

    swapchain_extent = surface_capabilities.currentExtent;
    if swapchain_extent.width == U32_MAX {
        swapchain_extent.width = clamp(
            window_size.width,
            surface_capabilities.minImageExtent.width,
            surface_capabilities.maxImageExtent.width);
        swapchain_extent.height = clamp(
            window_size.height,
            surface_capabilities.minImageExtent.height,
            surface_capabilities.maxImageExtent.height);
    }

    swapchain_create_info := VkSwapchainCreateInfoKHR.{
        surface          = surface,
        minImageCount    = swapchain_image_count,
        imageFormat      = surface_format.format,
        imageColorSpace  = surface_format.colorSpace,
        imageExtent      = swapchain_extent,
        imageArrayLayers = 1,
        imageUsage       = .COLOR_ATTACHMENT_BIT | .TRANSFER_DST_BIT,
        imageSharingMode = .EXCLUSIVE,
     // queueFamilyIndexCount = u32;
     // pQueueFamilyIndices   = *u32;
        preTransform     = surface_capabilities.currentTransform,
        compositeAlpha   = .OPAQUE_BIT_KHR,
        presentMode      = present_mode,
        clipped          = VK_TRUE,
     // oldSwapchain     = VkSwapchainKHR,  // todo: use this to allow recreating swapchain without interrupting rendering
    };
    VK_CHECK(vkCreateSwapchainKHR(device, *swapchain_create_info, null, *swapchain));
    set_object_name(swapchain, "Swapchain");

    result, swapchain_images = vkGetSwapchainImagesKHR(device, swapchain);
    VK_CHECK(result, "GetSwapchainImagesKHR");

    assert(swapchain_images.count == swapchain_image_count);

    image_view_create_info := VkImageViewCreateInfo.{
        viewType = ._2D,
        format = swapchain_create_info.imageFormat,
        subresourceRange = .{ .COLOR_BIT, 0, 1, 0, 1 },
    };
    swapchain_image_views = NewArray(swapchain_images.count, VkImageView, initialize=false);
    for swapchain_images {
        image_view_create_info.image = it;
        VK_CHECK(vkCreateImageView(device, *image_view_create_info, null, *swapchain_image_views[it_index]));
        set_object_name(it, tprint("Swapchain Image #%", it_index));
        set_object_name(swapchain_image_views[it_index], tprint("Swapchain Image View #%", it_index));
        log("Created swapchain_image_view #%: %", it_index, swapchain_image_views[it_index]);
    }

    return true;
}

destroy_swapchain_and_image_views :: () {
    for swapchain_image_views {
        vkDestroyImageView(device, it, null);
    }
    array_reset(*swapchain_image_views);
    array_reset(*swapchain_images);
    vkDestroySwapchainKHR(device, swapchain, null);
    swapchain = null;
}

create_render_pass :: () -> success: bool {
    render_pass_create_info := VkRenderPassCreateInfo.{
        //--------------------------------------------
        attachmentCount = 2,  // v MUST MATCH ARRAY v
        //--------------------------------------------
        pAttachments    = VkAttachmentDescription.[
            // color attachment
            {
                // flags          = VkAttachmentDescriptionFlags,
                format         = surface_format.format,
                samples        = ._1_BIT,
                loadOp         = .CLEAR,
                storeOp        = .STORE,
                stencilLoadOp  = .DONT_CARE,
                stencilStoreOp = .DONT_CARE,
                initialLayout  = .UNDEFINED,
                finalLayout    = .PRESENT_SRC_KHR,
            },
            // depth attachment
            {
                // flags          = VkAttachmentDescriptionFlags,
                format         = depth_image.format,
                samples        = ._1_BIT,
                loadOp         = .CLEAR,
                storeOp        = .DONT_CARE,  // change to be STORE if we want to use depth buffer later
                stencilLoadOp  = .DONT_CARE,
                stencilStoreOp = .DONT_CARE,
                initialLayout  = .UNDEFINED,
                finalLayout    = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
            }].data,
        //-----------------------------------------
        subpassCount = 1,  // v MUST MATCH ARRAY v
        //-----------------------------------------
        pSubpasses      = VkSubpassDescription.[
            {
                // flags                   = VkSubpassDescriptionFlags,
                pipelineBindPoint       = .GRAPHICS,
                // inputAttachmentCount    = 0,
                // pInputAttachments       = *input_attachment_reference,
                //----------------------------------------------------
                colorAttachmentCount    = 1,  // v MUST MATCH ARRAY v
                //----------------------------------------------------
                pColorAttachments       = VkAttachmentReference.[
                    {
                        attachment = 0,
                        layout     = .COLOR_ATTACHMENT_OPTIMAL,
                    }].data,
                // pResolveAttachments     =*VkAttachmentReference,  // for multi-sampling?
                pDepthStencilAttachment = VkAttachmentReference.[
                    {
                        attachment = 1,
                        layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
                    }].data,
                // preserveAttachmentCount = u32,
                // pPreserveAttachments    = *u32,
            }].data,
        //--------------------------------------------
        dependencyCount = 1,  // v MUST MATCH ARRAY v
        //--------------------------------------------
        pDependencies   = VkSubpassDependency.[
            {
                srcSubpass      = VK_SUBPASS_EXTERNAL,  // the implicit subpass before the render pass
                dstSubpass      = 0,
                srcStageMask    = .COLOR_ATTACHMENT_OUTPUT_BIT | .LATE_FRAGMENT_TESTS_BIT,
                dstStageMask    = .COLOR_ATTACHMENT_OUTPUT_BIT | .EARLY_FRAGMENT_TESTS_BIT,
                srcAccessMask   = .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
                dstAccessMask   = .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
                // dependencyFlags = VkDependencyFlags,
            }].data,
    };
    VK_CHECK(vkCreateRenderPass(device, *render_pass_create_info, null, *render_pass));
    set_object_name(render_pass, "Render Pass");

    log("Created render_pass: %", render_pass);
    return true;
}

destroy_render_pass :: () {
    vkDestroyRenderPass(device, render_pass, null);
    render_pass = null;
}

create_shader_module :: (filepath: string) -> success: bool, result: VkShaderModule = null {
    shader_data, success := read_entire_file(filepath, log_errors=true);
    if !success return false;
    defer free(shader_data);

    log("Loaded shader: % (% bytes)", filepath, shader_data.count);

    shader_module_create_info := VkShaderModuleCreateInfo.{
        codeSize = xx shader_data.count,
        pCode = xx shader_data.data
    };

    shader_module: VkShaderModule;
    VK_CHECK(vkCreateShaderModule(device, *shader_module_create_info, null, *shader_module));
    set_object_name(shader_module, tprint("Shader Module (%)", filepath));
    return true, shader_module;
}

create_graphics_pipeline :: () -> bool {
    success, shader_module := create_shader_module("assets/shaders/shader.spv");
    if !success return false;
    defer vkDestroyShaderModule(device, shader_module, null);

    descriptor_set_layout_create_info := VkDescriptorSetLayoutCreateInfo.{
        //-----------------------------------------
        // NOTE: Must also match VkDescriptorPoolCreateInfo.pPoolSizes!
        //-----------------------------------------
        bindingCount = 2,  // v MUST MATCH ARRAY v
        //---------------------------------------
        pBindings = VkDescriptorSetLayoutBinding.[
            {
                binding            = 0,
                descriptorType     = .UNIFORM_BUFFER,
                descriptorCount    = 1,  // >1 for arrays, e.g. bone transform buffers
                stageFlags         = .VERTEX_BIT | .FRAGMENT_BIT,
                //pImmutableSamplers = *VkSampler,
            },{
                binding            = 1,
                descriptorType     = .COMBINED_IMAGE_SAMPLER,
                descriptorCount    = 1,
                stageFlags         = .FRAGMENT_BIT,
                //pImmutableSamplers = *VkSampler,
            }].data,
    };
    VK_CHECK(vkCreateDescriptorSetLayout(device, *descriptor_set_layout_create_info, null, *descriptor_set_layout));
    set_object_name(descriptor_set_layout, "Descriptor Set Layout");

    push_constant_ranges := VkPushConstantRange.[
        {
            // stageFlags = .VERTEX_BIT | .FRAGMENT_BIT,
            //offset     = u32,
            //size       = u32,
        }
    ];
    pipeline_layout_create_info := VkPipelineLayoutCreateInfo.{
        setLayoutCount         = 1,
        pSetLayouts            = *descriptor_set_layout,
        // pushConstantRangeCount = 0,  // push_constant_ranges.count  // for shader constants, static branching
        // pPushConstantRanges    = push_constant_ranges.data,
    };
    VK_CHECK(vkCreatePipelineLayout(device, *pipeline_layout_create_info, null, *pipeline_layout));
    set_object_name(pipeline_layout, "Pipeline Layout");

    graphics_pipeline_create_info := VkGraphicsPipelineCreateInfo.{
        //---------------------------------------
        stageCount = 2,  // v MUST MATCH ARRAY v
        //---------------------------------------
        pStages = VkPipelineShaderStageCreateInfo.[
            {
                stage  = .VERTEX_BIT,
                module = shader_module,
                pName  = "vertMain",
                // pSpecializationInfo  // for shader constants; not used
            }, {
                stage  = .FRAGMENT_BIT,
                module = shader_module,
                pName  = "fragMain",
            }].data,
        pVertexInputState = VkPipelineVertexInputStateCreateInfo.[
            {
                //----------------------------------------------------------
                vertexBindingDescriptionCount = 1,  // v MUST MATCH ARRAY v
                //----------------------------------------------------------
                pVertexBindingDescriptions = VkVertexInputBindingDescription.[
                    {
                        binding = 0,
                        stride = size_of(Vertex),
                        inputRate = .VERTEX,  // or INSTANCE, if buffer contains 1 element per instance (e.g. xform matrices)
                    }].data,
                //------------------------------------------------------------
                vertexAttributeDescriptionCount = 4,  // v MUST MATCH ARRAY v
                //------------------------------------------------------------
                pVertexAttributeDescriptions = VkVertexInputAttributeDescription.[
                    {
                        location = 0,
                        binding = 0,
                        format = .R32G32B32_SFLOAT,
                        offset = #run offset_of(Vertex, "position"),
                    },{
                        location = 1,
                        binding = 0,
                        format = .R32G32B32A32_SFLOAT,
                        offset = #run offset_of(Vertex, "color"),
                    },{
                        location = 2,
                        binding = 0,
                        format = .R32G32_SFLOAT,
                        offset = #run offset_of(Vertex, "uv"),
                    },{
                        location = 3,
                        binding = 0,
                        format = .R32G32B32_SFLOAT,
                        offset = #run offset_of(Vertex, "barycentric"),
                    }].data,
            }].data,
        pInputAssemblyState = VkPipelineInputAssemblyStateCreateInfo.[
            // note: we're using dynamic topology/primitive restart, but topology should be set to
            //       something in the same topology class as the intended dynamic state(s)
            {
                topology = .TRIANGLE_LIST,
            }].data,
        pTessellationState = null,
        pViewportState = VkPipelineViewportStateCreateInfo.[
            // note: we're using dynamic viewport/scissor, so no data is passed here
            {
                viewportCount = 1,
                scissorCount = 1,
            }].data,
        pRasterizationState = VkPipelineRasterizationStateCreateInfo.[
            // note: for shadow maps: depthClampEnable, depthBias*
            {
                polygonMode = .FILL,       // .LINE for wireframe, but making this dynamic requires an extension. try using a barycentric wireframe shader instead. could be cool.
                cullMode    = .BACK_BIT,   // cull backfaces
                frontFace   = .CLOCKWISE,  // maybe i'll change this to CCW later.. hmm
                lineWidth   = 1.0,         // > 1.0 requires wideLines GPU feature
                cullMode    = .NONE,       // for debugging
                // polygonMode = .LINE,
            }].data,
        pMultisampleState = VkPipelineMultisampleStateCreateInfo.[
            // todo: requires enabling a physical device feature, disabled for now
            {
                rasterizationSamples  = ._1_BIT,
                // sampleShadingEnable   = VK_FALSE,
            }].data,
        pDepthStencilState = VkPipelineDepthStencilStateCreateInfo.[
            // todo: configure depth-testing and depth buffers
            {
                depthTestEnable       = VK_TRUE,
                depthWriteEnable      = VK_TRUE,
                depthCompareOp        = .LESS,
                depthBoundsTestEnable = VK_FALSE,
                stencilTestEnable     = VK_FALSE,
                //front                 = VkStencilOpState.{},
                //back                  = VkStencilOpState.{},
                minDepthBounds        = 0.0,  // for depthBoundsTestEnable
                maxDepthBounds        = 1.0,  // for depthBoundsTestEnable
            }].data,
        pColorBlendState = VkPipelineColorBlendStateCreateInfo.[
            {
                //--------------------------------------------
                // pseudocode for blend logic:
                //
                // finalColor.rgb = (srcColorBlendFactor * newColor.rgb) <colorBlendOp> (dstColorBlendFactor * oldColor.rgb);
                // finalColor.a   = (srcAlphaBlendFactor * newColor.a  ) <alphaBlendOp> (dstAlphaBlendFactor * oldColor.a  );
                // finalColor     = finalColor & colorWriteMask;
                //--------------------------------------------
                attachmentCount = 1,  // v MUST MATCH ARRAY v
                //--------------------------------------------
                pAttachments = VkPipelineColorBlendAttachmentState.[
                    {
                        blendEnable         = VK_TRUE,
                        srcColorBlendFactor = .SRC_ALPHA,
                        dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
                        colorBlendOp        = .ADD,
                        srcAlphaBlendFactor = .ONE,
                        dstAlphaBlendFactor = .ZERO,
                        alphaBlendOp        = .ADD,
                        colorWriteMask      = .R_BIT | .G_BIT | .B_BIT | .A_BIT,
                    }].data,
                //blendConstants = [4] float,  // the CONSTANT blend color (when BlendFactor has CONSTANT in it), akin to glBlendColor(). not used.
            }].data,
        pDynamicState = VkPipelineDynamicStateCreateInfo.[
            {
                //----------------------------------------------
                dynamicStateCount = 4,  // v MUST MATCH ARRAY v
                //----------------------------------------------
                pDynamicStates = VkDynamicState.[
                    .VIEWPORT,
                    .SCISSOR,
                    //.BLEND_CONSTANTS,
                    .PRIMITIVE_TOPOLOGY,
                    .PRIMITIVE_RESTART_ENABLE,
                ].data,
            }].data,
        layout = pipeline_layout,
        renderPass = render_pass,
        subpass = 0,
        // basePipelineHandle = VkPipeline,
        // basePipelineIndex  = s32,
        // pNext = *PipelineRenderingCreateInfo,  // for dynamic rendering, we would do this
    };

    // pipeline_cache: VkPipelineCache;
    // vkCreatePipelineCache()
    pipeline_cache := null;
    VK_CHECK(vkCreateGraphicsPipelines(device, pipeline_cache, 1, *graphics_pipeline_create_info, null, *graphics_pipeline));
    set_object_name(graphics_pipeline, "Graphics Pipeline");

    return true;
}

destroy_graphics_pipeline :: () {
    vkDestroyPipeline(device, graphics_pipeline, null);
    graphics_pipeline = null;
    vkDestroyPipelineLayout(device, pipeline_layout, null);
    pipeline_layout = null;
    vkDestroyDescriptorSetLayout(device, descriptor_set_layout, null);
    descriptor_set_layout = null;
}

create_framebuffers :: () -> bool {
    framebuffer_create_info := VkFramebufferCreateInfo.{
        renderPass      =  render_pass,
     // attachmentCount =  1,            // set in loop below
     // pAttachments    = *VkImageView,  // set in loop below
        width           =  swapchain_extent.width,
        height          =  swapchain_extent.height,
        layers          =  1,
    };

    framebuffers = NewArray(swapchain_image_views.count, VkFramebuffer, initialize=false);
    for * framebuffers {
        attachments := VkImageView.[ swapchain_image_views[it_index], depth_image.view ];
        framebuffer_create_info.attachmentCount = attachments.count;
        framebuffer_create_info.pAttachments = attachments.data;
        VK_CHECK(vkCreateFramebuffer(device, *framebuffer_create_info, null, it));
        set_object_name(it.*, tprint("Framebuffer #%", it_index));
        log("Created framebuffer: %", it.*);
    }

    return true;
}

destroy_framebuffers :: () {
    for framebuffers {
        vkDestroyFramebuffer(device, it, null);
    }
    array_reset(*framebuffers);
}

create_texture_sampler :: () -> bool {
    sampler_create_info := VkSamplerCreateInfo.{
        magFilter               = .LINEAR,
        minFilter               = .LINEAR,
        mipmapMode              = .LINEAR,
        addressModeU            = .REPEAT,  // REPEAT, MIRRORED_REPEAT, CLAMP_TO_EDGE, CLAMP_TO_BORDER, MIRROR_CLAMP_TO_EDGE
        addressModeV            = .REPEAT,
        addressModeW            = .REPEAT,
        mipLodBias              = 0.0,
        anisotropyEnable        = ifx physical_device_properties.limits.maxSamplerAnisotropy then VK_TRUE else VK_FALSE,
        maxAnisotropy           = physical_device_properties.limits.maxSamplerAnisotropy,
        compareEnable           = VK_FALSE,
        compareOp               = .ALWAYS,
        minLod                  = 0.0,
        maxLod                  = 0.0,
        borderColor             = .INT_OPAQUE_BLACK,
        unnormalizedCoordinates = VK_FALSE,  // if true, UV coords are in width/height space instead of 0-1 (weird..)
    };
    VK_CHECK(vkCreateSampler(device, *sampler_create_info, null, *sampler));

    return true;
}

destroy_texture_sampler :: () {
    vkDestroySampler(device, sampler, null);
}

create_command_pools_and_barriers :: () -> bool {
    for * transfer_command_pools {
        command_pool_create_info := VkCommandPoolCreateInfo.{
            flags            = .TRANSIENT_BIT,  // hint that it's "short-lived" (per-frame in our case)
            queueFamilyIndex = transfer_queue_family_index,
        };
        VK_CHECK(vkCreateCommandPool(device, *command_pool_create_info, null, it));
        set_object_name(it.*, tprint("Transfer Command Pool #%", it_index));
    }

    for transfer_command_pools {
        command_buffer_allocate_info := VkCommandBufferAllocateInfo.{
            commandPool        = it,
            level              = .PRIMARY,
            commandBufferCount = 1,
        };
        VK_CHECK(vkAllocateCommandBuffers(device, *command_buffer_allocate_info, *transfer_command_buffers[it_index]));
        set_object_name(it, tprint("Transfer Command Buffer #%", it_index));
    }

    for * render_command_pools {
        command_pool_create_info := VkCommandPoolCreateInfo.{
            flags            = .TRANSIENT_BIT,  // hint that it's "short-lived" (per-frame in our case)
            queueFamilyIndex = render_queue_family_index,
        };
        VK_CHECK(vkCreateCommandPool(device, *command_pool_create_info, null, it));
        set_object_name(it.*, tprint("Render Command Pool #%", it_index));
    }

    for render_command_pools {
        command_buffer_allocate_info := VkCommandBufferAllocateInfo.{
            commandPool        = it,
            level              = .PRIMARY,
            commandBufferCount = 1,
        };
        VK_CHECK(vkAllocateCommandBuffers(device, *command_buffer_allocate_info, *render_command_buffers[it_index]));
        set_object_name(it, tprint("Render Command Buffer #%", it_index));
    }

    fence_create_info := VkFenceCreateInfo.{
        flags = .SIGNALED_BIT,  // start it signaled so that the first frame block on a non-existent previous frame
    };
    VK_CHECK(vkCreateFence(device, *fence_create_info, null, *frame_fences[0]));
    set_object_name(frame_fences[0], "Frame Fence #0");
    VK_CHECK(vkCreateFence(device, *fence_create_info, null, *frame_fences[1]));
    set_object_name(frame_fences[1], "Frame Fence #1");

    image_available_semaphores = NewArray(swapchain_images.count, VkSemaphore, initialize=false);
    render_finished_semaphores = NewArray(swapchain_images.count, VkSemaphore, initialize=false);

    semaphore_create_info: VkSemaphoreCreateInfo;
    for * transfer_finished_semaphores {
        VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, it));
        set_object_name(it.*, tprint("Transfer Finished Sempahore #%", it_index));
        log("Created transfer_finished_sempahore #%: %", it_index, it.*);
    }
    for * image_available_semaphores {
        VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, it));
        set_object_name(it.*, tprint("Image Available Sempahore #%", it_index));
        log("Created image_available_semaphore #%: %", it_index, it.*);
    }
    for * render_finished_semaphores {
        VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, it));
        set_object_name(it.*, tprint("Render Finished Sempahore #%", it_index));
        log("Created render_finished_semaphore #%: %", it_index, it.*);
    }

    return true;
}

destroy_command_pools_and_barriers :: () {
    for * frame_fences {
        vkDestroyFence(device, it.*, null);
        it.* = null;
    }

    for transfer_finished_semaphores {
        vkDestroySemaphore(device, it, null);
    }
    for image_available_semaphores {
        vkDestroySemaphore(device, it, null);
    }
    array_reset(*image_available_semaphores);

    for render_finished_semaphores {
        vkDestroySemaphore(device, it, null);
    }
    array_reset(*render_finished_semaphores);

    for * transfer_command_pools {
        vkDestroyCommandPool(device, it.*, null);
        it.* = null;
    }
    for * render_command_pools {
        vkDestroyCommandPool(device, it.*, null);
        it.* = null;
    }
}

find_memory_type :: (type_filter: u32, desired_properties: VkMemoryPropertyFlags, loc := #caller_location) -> success: bool, memory_type_index: u32 = U32_MAX {
    // todo: calling this every time is stupid, cache it
    memory_properties: VkPhysicalDeviceMemoryProperties;
    vkGetPhysicalDeviceMemoryProperties(physical_device, *memory_properties);

    for 0..memory_properties.memoryTypeCount-1 {
        if (type_filter & (1 << it)) && (memory_properties.memoryTypes[it].propertyFlags & desired_properties) == desired_properties {
            return true, it;
        }
    }

    log_error("Unable to find memory heap with desired properties: %", desired_properties, loc=loc);
    return false;
}

create_buffer :: (debug_name: string, size: int, usage: VkBufferUsageFlags, properties: VkMemoryPropertyFlags, buffer: *$T/interface Device_Buffer, loc := #caller_location) -> bool {
    buffer.size = size;

    buffer_create_info := VkBufferCreateInfo.{
        size = xx buffer.size,
        usage = usage,
        sharingMode = .EXCLUSIVE,
     // queueFamilyIndexCount = 0,
     // pQueueFamilyIndices = *u32,
    };
    VK_CHECK(vkCreateBuffer(device, *buffer_create_info, null, *buffer.buffer), loc=loc);
    set_object_name(buffer.buffer, debug_name);

    memory_requirements: VkMemoryRequirements;
    vkGetBufferMemoryRequirements(device, buffer.buffer, *memory_requirements);

    memory_found, memory_type_index := find_memory_type(memory_requirements.memoryTypeBits, properties, loc=loc);
    if !memory_found return false;

    result: VkResult;

    memory_alloc_info := VkMemoryAllocateInfo.{
        allocationSize = memory_requirements.size,
        memoryTypeIndex = memory_type_index,
    };
    VK_CHECK(vkAllocateMemory(device, *memory_alloc_info, null, *buffer.memory), intercept=*result);
    if result != .SUCCESS {
        destroy_buffer(buffer);
        return false;
    }
    set_object_name(buffer.memory, tprint("% Memory", debug_name));

    VK_CHECK(vkBindBufferMemory(device, buffer.buffer, buffer.memory, 0), intercept=*result);
    if result != .SUCCESS {
        destroy_buffer(buffer);
        return false;
    }

    return true;
}

destroy_buffer :: (buffer: *$T/interface Device_Buffer) {
    vkDestroyBuffer(device, buffer.buffer, null);
    vkFreeMemory(device, buffer.memory, null);
    buffer.* = .{};
}

transfer_queue_begin :: (flight_frame_index: int) -> bool {
    command_buffer_begin_info := VkCommandBufferBeginInfo.{
        flags = .ONE_TIME_SUBMIT_BIT,
    };
    VK_CHECK(vkBeginCommandBuffer(transfer_command_buffers[flight_frame_index], *command_buffer_begin_info));

    return true;
}

// TODO: Maybe take copy_regions: [] Copy_Region and if it's empty, do a full buffer copy?
transfer_queue_copy_buffer_to_buffer :: (flight_frame_index: int, src: VkBuffer, dst: VkBuffer, size: int, offset: u64 = 0) {
    buffer_copy := VkBufferCopy.{
        srcOffset = offset,
        dstOffset = offset,
        size = xx size,
    };
    vkCmdCopyBuffer(transfer_command_buffers[flight_frame_index], src, dst, 1, *buffer_copy);
}

transfer_queue_copy_buffer_to_image :: (flight_frame_index: int, src: VkBuffer, dst: VkImage, width: int, height: int) {
    buffer_image_copy := VkBufferImageCopy.{
        bufferOffset      = 0,
        bufferRowLength   = 0,
        bufferImageHeight = 0,
        imageSubresource  = VkImageSubresourceLayers.{
            aspectMask     = .COLOR_BIT,
            mipLevel       = 0,
            baseArrayLayer = 0,
            layerCount     = 1,
        },
        imageOffset       = .{},
        imageExtent       = .{ xx width, xx height, 1 },
    };
    vkCmdCopyBufferToImage(transfer_command_buffers[flight_frame_index], src, dst, .TRANSFER_DST_OPTIMAL, 1, *buffer_image_copy);
}

transfer_queue_transition_image_layout :: (flight_frame_index: int, image: VkImage, format: VkFormat, old_layout: VkImageLayout, new_layout: VkImageLayout) -> bool {
    src_access_mask: VkAccessFlagBits;
    dst_access_mask: VkAccessFlagBits;
    src_stage: VkPipelineStageFlags;
    dst_stage: VkPipelineStageFlags;

    if (old_layout == .UNDEFINED && new_layout == .TRANSFER_DST_OPTIMAL) {
        src_access_mask = 0;
        dst_access_mask = .TRANSFER_WRITE_BIT;
        src_stage = .TOP_OF_PIPE_BIT;
        dst_stage = .TRANSFER_BIT;
    } else if (old_layout == .TRANSFER_DST_OPTIMAL && new_layout == .SHADER_READ_ONLY_OPTIMAL) {
        src_access_mask = .TRANSFER_WRITE_BIT;
        dst_access_mask = .SHADER_READ_BIT;
        src_stage = .TRANSFER_BIT;
        dst_stage = .FRAGMENT_SHADER_BIT;
    } else {
        log_error("Unsupported image layout transition: % -> %", old_layout, new_layout);
        return false;
    }

    image_memory_barrier := VkImageMemoryBarrier.{
        srcAccessMask       = src_access_mask,
        dstAccessMask       = dst_access_mask,
        oldLayout           = old_layout,
        newLayout           = new_layout,
        srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        image               = image,
        subresourceRange    = VkImageSubresourceRange.{
            aspectMask     = .COLOR_BIT,
            baseMipLevel   = 0,
            levelCount     = 1,
            baseArrayLayer = 0,
            layerCount     = 1,
        },
    };
    vkCmdPipelineBarrier(
        commandBuffer            = transfer_command_buffers[flight_frame_index],
        srcStageMask             = src_stage,
        dstStageMask             = dst_stage,
        dependencyFlags          = 0, // or .BY_REGION_BIT for reads to partial writes??
        memoryBarrierCount       = 0,
        pMemoryBarriers          = null, //*VkMemoryBarrier,
        bufferMemoryBarrierCount = 0,
        pBufferMemoryBarriers    = null, //*VkBufferMemoryBarrier,
        imageMemoryBarrierCount  = 1,
        pImageMemoryBarriers     = *image_memory_barrier
    );

    return true;
}

transfer_queue_submit :: (flight_frame_index: int, $initial_fill := false) -> bool {
    command_buffer := transfer_command_buffers[flight_frame_index];

    VK_CHECK(vkEndCommandBuffer(command_buffer));

    signal_semaphores: [] VkSemaphore;
    #if !initial_fill {
        signal_semaphores = .[ transfer_finished_semaphores[flight_frame_index] ];
    }

    submit_info := VkSubmitInfo.{
        // pWaitDstStageMask = VkPipelineStageFlags.[.VERTEX_INPUT_BIT].data,
        commandBufferCount = 1,
        pCommandBuffers = *command_buffer,
        signalSemaphoreCount = xx signal_semaphores.count,
        pSignalSemaphores = signal_semaphores.data,
    };

    fence: VkFence;
    #if initial_fill {
        fence = frame_fences[0];
        VK_CHECK(vkResetFences(device, 1, *fence));
    }
    VK_CHECK(vkQueueSubmit(transfer_queue, 1, *submit_info, fence));

    return true;
}

create_staged_buffer :: (debug_name: string, usage: VkBufferUsageFlags, buffer_regions: [] Buffer_Region($T), device_buffer: *Device_Buffer, device_buffer_staging: *Mappable_Device_Buffer) -> bool {
    buffer_size := 0;
    for buffer_regions {
        buffer_size += it.storage.allocated;
    }
    buffer_size *= size_of(T);

    if !create_buffer(tprint("% (staging)", debug_name), buffer_size, .TRANSFER_SRC_BIT,
            .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT, device_buffer_staging)
        return false;

    if !create_buffer(tprint("% (device)", debug_name), buffer_size, .TRANSFER_DST_BIT | usage,
            .DEVICE_LOCAL_BIT, device_buffer)
        return false;

    VK_CHECK(vkMapMemory(device, device_buffer_staging.memory, 0, xx device_buffer_staging.size, 0, *device_buffer_staging.mapped));
    offset := 0;
    for * buffer_regions {
        it.offset = offset;

        bytes_in_use := it.storage.count * size_of(T);
        memcpy(device_buffer_staging.mapped + offset, it.storage.data, bytes_in_use);

        pool_size := it.storage.allocated * size_of(T);
        offset += pool_size;
    }

    transfer_queue_copy_buffer_to_buffer(0, device_buffer_staging.buffer, device_buffer.buffer, device_buffer.size);

    return true;
}

destroy_staged_buffer :: (device_buffer: *Device_Buffer, device_buffer_staging: *Mappable_Device_Buffer) {
    destroy_buffer(device_buffer);
    destroy_buffer(device_buffer_staging);
}

query_map_cell :: (pos: Vector3) -> cell: Vector2, remainder: Vector2 {
    terrain_size := Vector2.{ heightmap.width * heightmap.xz_scale, heightmap.height * heightmap.xz_scale };

    grid_pos: Vector2;
    grid_pos.x = (pos.z + terrain_size.x/2.0) / heightmap.xz_scale;
    grid_pos.y = (pos.x + terrain_size.y/2.0) / heightmap.xz_scale;

    cell: Vector2;
    cell.x = clamp(floor(grid_pos.x), 0, heightmap.width  - 2.0); // -2 because we need +1 cells for interpolation
    cell.y = clamp(floor(grid_pos.y), 0, heightmap.height - 2.0); // -2 because we need +1 cells for interpolation

    remainder: Vector2;
    remainder.x = grid_pos.x - cell.x;
    remainder.y = grid_pos.y - cell.y;

    return cell, remainder;
}

query_height :: (pos: Vector3) -> float {
    idx: [3] int;
    cell, remainder := query_map_cell(player.position);
    if remainder.x + remainder.y < 1.0 {
        // top left triangle of grid cell
        idx[0] = xx (cell.y * heightmap.width + cell.x);
        idx[1] = xx (cell.y * heightmap.width + cell.x+1);
        idx[2] = xx ((cell.y+1) * heightmap.width + cell.x);
    } else {
        // bottom right triangle of grid cell
        idx[0] = xx (cell.y * heightmap.width + cell.x+1);
        idx[1] = xx ((cell.y+1) * heightmap.width + cell.x);
        idx[2] = xx ((cell.y+1) * heightmap.width + cell.x+1);
    }

    p0 := heightmap.vertices[idx[0]].position;
    p1 := heightmap.vertices[idx[1]].position;
    p2 := heightmap.vertices[idx[2]].position;

    denom    := ((p1.x - p2.x)*(p0.z - p2.z)) + ((p2.z - p1.z)*(p0.x - p2.x));
    weight_0 := (((p1.x - p2.x)*(pos.z - p2.z)) + ((p2.z - p1.z)*(pos.x - p2.x))) / denom;
    weight_1 := (((p2.x - p0.x)*(pos.z - p2.z)) + ((p0.z - p2.z)*(pos.x - p2.x))) / denom;
    weight_2 := 1 - weight_0 - weight_1;
    height := weight_0 * p0.y + weight_1 * p1.y + weight_2 * p2.y;
    return height;
}

load_heightmap_from_image :: (filepath: string) -> bool {
    w, h, channels: s32;
    pixels := stbi_load(filepath.data, *w, *h, *channels, xx STBI.grey);
    if !pixels return false;
    defer stbi_image_free(pixels);

    log("Loaded heightmap: % (% x %, % channels)", filepath, w, h, channels);

    heightmap.width = clamp(w, 0, HEIGHTMAP_CHUNK_MAX_WIDTH);
    heightmap.height = clamp(h, 0, HEIGHTMAP_CHUNK_MAX_WIDTH);

    array_reserve(*heightmap.vertices, heightmap.width * heightmap.height);

    // apply a scale+shift to the height data
    for ty: 0..heightmap.height-1 {
        for tx: 0..heightmap.width-1 {
            // retrieve texel for (i,j) tex coord
            texel := pixels + (ty*w + tx);
            // raw height at coordinate
            raw_y := texel[0];
            elevation := raw_y/255.0;

            color: Vector4;
            if elevation < 0.25 {
                color = WATER_BLUE_LINEAR;
            } else if elevation < 0.26 {
                color = BEACH_BROWN_LINEAR;
            } else if elevation < 0.35 {
                color = GRASS_GREEN_LINEAR;
            } else if elevation < 0.40 {
                color = LOW_ROCK_GRAY_LINEAR;
            } else if elevation < 0.50 {
                color = HIGH_ROCK_GRAY_LINEAR;
            } else {
                color = SNOW_WHITE_LINEAR;
            }

            color.x = clamp(color.x + random_get_within_range(-0.03, 0.03), 0, 1);
            color.y = clamp(color.y + random_get_within_range(-0.03, 0.03), 0, 1);
            color.z = clamp(color.z + random_get_within_range(-0.03, 0.03), 0, 1);

            vertex := Vertex.{
                // note: x is height and y is width to get the winding order correct
                position = {
                    x = -heightmap.height/2.0 + ty,
                    y = raw_y * heightmap.y_scale + heightmap.y_shift,
                    z = -heightmap.width/2.0 + tx,
                },
                color = color,
                // color = Vector4.{ tx/heightmap.width.(float), 0, xx ty/heightmap.width.(float), 1 },  // DEBUG: X/Z position
            };
            vertex.position *= heightmap.xz_scale;
            array_add(*heightmap.vertices, vertex);
        }
    }

    return true;
}

create_image :: (debug_name: string, width: int, height: int, format: VkFormat, tiling: VkImageTiling,
        usage: VkImageUsageFlags, properties: VkMemoryPropertyFlags, image: *Image) -> bool
{
    image_create_info := VkImageCreateInfo.{
        // flags                 =  VkImageCreateFlags,
        imageType             =  ._2D,
        format                =  format,
        extent                =  VkExtent3D.{ width=xx width, height=xx height, depth=1 },
        mipLevels             =  1,
        arrayLayers           =  1,
        samples               =  ._1_BIT,
        tiling                =  tiling,
        usage                 =  usage,
        sharingMode           =  .EXCLUSIVE,
        // queueFamilyIndexCount =  u32,
        // pQueueFamilyIndices   = *u32,  // only useful if sharingMode is CONCURRENT
        initialLayout         =  .UNDEFINED,
    };

    VK_CHECK(vkCreateImage(device, *image_create_info, null, *image.image));
    set_object_name(image.image, debug_name);

    memory_requirements: VkMemoryRequirements;
    vkGetImageMemoryRequirements(device, image.image, *memory_requirements);

    success, memory_type_index := find_memory_type(memory_requirements.memoryTypeBits, properties);
    if !success return false;

    memory_allocate_info := VkMemoryAllocateInfo.{
        allocationSize = memory_requirements.size,
        memoryTypeIndex = memory_type_index,
    };
    VK_CHECK(vkAllocateMemory(device, *memory_allocate_info, null, *image.memory));
    VK_CHECK(vkBindImageMemory(device, image.image, image.memory, 0));

    image.format = format;
    return true;
}

destroy_image :: (image: *Image) {
    vkDestroyImageView(device, image.view, null);
    vkDestroyImage(device, image.image, null);
    vkFreeMemory(device, image.memory, null);
    image.* = .{};
}

create_texture_image :: (filepath: string) -> bool {
    w, h, channels: s32;
    pixels := stbi_load(filepath.data, *w, *h, *channels, xx STBI.rgb_alpha);
    if !pixels return false;
    defer stbi_image_free(pixels);

    image_size := w * h * xx STBI.rgb_alpha;
    if !create_buffer(tprint("Texture Image Staging Buffer (%)", filepath), image_size,
            .TRANSFER_SRC_BIT, .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT,
            *texture_image_staging)
        return false;

    VK_CHECK(vkMapMemory(device, texture_image_staging.memory, 0, xx texture_image_staging.size, 0, *texture_image_staging.mapped));
    memcpy(texture_image_staging.mapped, pixels, texture_image_staging.size);
    vkUnmapMemory(device, texture_image_staging.memory);

    #if SRGB {
        format := VkFormat.R8G8B8A8_SRGB;
    } else {
        format := VkFormat.R8G8B8A8_UNORM;
    }

    if !create_image(tprint("Texture Image (%)", filepath), w, h, format, .OPTIMAL,
            .TRANSFER_DST_BIT | .SAMPLED_BIT, .DEVICE_LOCAL_BIT, *texture_image)
        return false;

    image_view_create_info := VkImageViewCreateInfo.{
        image            = texture_image.image,
        viewType         = ._2D,
        format           = format,
        subresourceRange = .{ .COLOR_BIT, 0, 1, 0, 1 },
    };
    VK_CHECK(vkCreateImageView(device, *image_view_create_info, null, *texture_image.view));
    set_object_name(texture_image.view, "Texture Image View");

    if !transfer_queue_transition_image_layout(0, texture_image.image, format, .UNDEFINED, .TRANSFER_DST_OPTIMAL)
        return false;
    transfer_queue_copy_buffer_to_image(0, texture_image_staging.buffer, texture_image.image, w, h);
    if !transfer_queue_transition_image_layout(0, texture_image.image, format, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
        return false;

    return true;
}

destroy_texture_image :: () {
    destroy_image(*texture_image);
}

find_supported_format :: (candidates: [] VkFormat, tiling: VkImageTiling, features: VkFormatFeatureFlags) -> success: bool, VkFormat {
    for candidates {
        props: VkFormatProperties;
        vkGetPhysicalDeviceFormatProperties(physical_device, it, *props);

        if tiling == .LINEAR && (props.linearTilingFeatures & features) == features {
            return true, it;
        } else if tiling == .OPTIMAL && (props.optimalTilingFeatures & features) == features {
            return true, it;
        }
    }
    return false, .UNDEFINED;
}

find_depth_format :: () -> success: bool, VkFormat {
    success, format := find_supported_format([.D32_SFLOAT, .D32_SFLOAT_S8_UINT, .D24_UNORM_S8_UINT],
        .OPTIMAL, .DEPTH_STENCIL_ATTACHMENT_BIT);
    if !success {
        log_error("Failed to find supported depth format.");
    }
    return success, format;
}

has_stencil_component :: (format: VkFormat) -> bool {
    return format == .D32_SFLOAT_S8_UINT || format == .D24_UNORM_S8_UINT;
}

create_depth_image :: () -> bool {
    success, depth_format := find_depth_format();
    if !success return false;

    create_image("Depth Buffer Image", swapchain_extent.width, swapchain_extent.height, depth_format,
        .OPTIMAL, .DEPTH_STENCIL_ATTACHMENT_BIT, .DEVICE_LOCAL_BIT, *depth_image);

    image_view_create_info := VkImageViewCreateInfo.{
        image            = depth_image.image,
        viewType         = ._2D,
        format           = depth_format,
        subresourceRange = .{ .DEPTH_BIT, 0, 1, 0, 1 },
    };
    VK_CHECK(vkCreateImageView(device, *image_view_create_info, null, *depth_image.view));
    set_object_name(depth_image.view, "Depth Buffer Image View");

    // Render pass will do this for us, BUT maybe not if we switch to dynamic rendering??
    // https://vulkan-tutorial.com/Depth_buffering#page_Explicitly-transitioning-the-depth-image
    //transitionImageLayout(depthImage, depthFormat, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);

    return true;
}

destroy_depth_image :: () {
    destroy_image(*depth_image);
}

create_vertex_buffer :: () -> bool {
    result := create_staged_buffer("Vertex Buffer", .VERTEX_BUFFER_BIT, vertex_data.vertex_regions, *vertex_buffer, *vertex_buffer_staging);
    return result;
}

destroy_vertex_buffer :: () {
    destroy_staged_buffer(*vertex_buffer, *vertex_buffer_staging);
}

create_index_buffer :: () -> bool {
    result := create_staged_buffer("Index Buffer", .INDEX_BUFFER_BIT, vertex_data.index_regions, *index_buffer, *index_buffer_staging);
    return result;
}

destroy_index_buffer :: () {
    destroy_staged_buffer(*index_buffer, *index_buffer_staging);
}

create_uniform_buffers :: () -> bool {
    for * uniform_buffers {
        it.size = size_of(Per_Frame_Data);
        if !create_buffer("Uniform Buffer", size_of(Per_Frame_Data), .UNIFORM_BUFFER_BIT,
                .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT, it)
            return false;
        log("Created uniform buffer: % (% bytes)", it.buffer, it.size);
        VK_CHECK(vkMapMemory(device, it.memory, 0, xx it.size, 0, *it.mapped));
    }

    return true;
}

destroy_uniform_buffers :: () {
    for * uniform_buffers {
        destroy_buffer(it);
    }
}

create_descriptor_pool_and_sets :: () -> bool {
    descriptor_pool_create_info := VkDescriptorPoolCreateInfo.{
        maxSets = FRAMES_IN_FLIGHT,
        pPoolSizes = VkDescriptorPoolSize.[{
            type            = .UNIFORM_BUFFER,
            descriptorCount = FRAMES_IN_FLIGHT,
        },{
            type            = .COMBINED_IMAGE_SAMPLER,
            descriptorCount = FRAMES_IN_FLIGHT,
        }].data,
        //----------------------------------------
        poolSizeCount = 2,  // ^MUST MATCH ARRAY^
        //----------------------------------------
    };
    VK_CHECK(vkCreateDescriptorPool(device, *descriptor_pool_create_info, null, *descriptor_pool));
    set_object_name(descriptor_pool, "Descriptor Pool");

    // we need N copies of the layout.. -_-
    descriptor_set_layouts: [FRAMES_IN_FLIGHT] VkDescriptorSetLayout;
    for * descriptor_set_layouts {
        it.* = descriptor_set_layout;
    }

    descriptor_set_allocate_info := VkDescriptorSetAllocateInfo.{
        descriptorPool = descriptor_pool,
        descriptorSetCount = FRAMES_IN_FLIGHT,
        pSetLayouts = descriptor_set_layouts.data,
    };
    VK_CHECK(vkAllocateDescriptorSets(device, *descriptor_set_allocate_info, descriptor_sets.data));
    for descriptor_sets {
        set_object_name(it, tprint("Descriptor Set #%", it_index));
    }

    for descriptor_sets {
        write_descriptor_sets := VkWriteDescriptorSet.[
            {
                dstSet           = it,
                dstBinding       = 0,
                dstArrayElement  = 0,
                descriptorType   = .UNIFORM_BUFFER,
                //---------------------------------------------
                descriptorCount  = 1,  // v MUST MATCH ARRAY v
                //---------------------------------------------
                pBufferInfo      = VkDescriptorBufferInfo.[
                    {
                        buffer = uniform_buffers[it_index].buffer,
                        offset = 0,
                        range  = size_of(Per_Frame_Data),
                    }].data,
                // pImageInfo       = null,
                // pTexelBufferView = null,
            },{
                dstSet           = it,
                dstBinding       = 1,
                dstArrayElement  = 0,
                descriptorType   = .COMBINED_IMAGE_SAMPLER,
                //---------------------------------------------
                descriptorCount  = 1,  // v MUST MATCH ARRAY v
                //---------------------------------------------
                pImageInfo       = VkDescriptorImageInfo.[
                    {
                        sampler = sampler,
                        imageView = texture_image.view,
                        imageLayout = .SHADER_READ_ONLY_OPTIMAL,
                    }].data,
                // pBufferInfo      = null,
                // pTexelBufferView = null,
            }
        ];
        vkUpdateDescriptorSets(device, write_descriptor_sets.count, write_descriptor_sets.data, 0, null);
    }

    return true;
}

destroy_descriptor_pool_and_sets :: () {
    // sets implicitly destroyed by pool
    vkDestroyDescriptorPool(device, descriptor_pool, null);
}

swapchain_is_wrong_size :: () -> bool {
    result := window_size.width != xx swapchain_extent.width || window_size.height != xx swapchain_extent.height;
    return result;
}

recreate_swapchain :: () -> bool {
    vkDeviceWaitIdle(device);

    destroy_framebuffers();
    destroy_depth_image();
    destroy_swapchain_and_image_views();

    if !create_swapchain_and_image_views() return false;
    if !create_depth_image() return false;
    if !create_framebuffers() return false;

    return true;
}

to_radians :: (degrees: float) -> float {
    return degrees * PI / 180;
}

printed := false;

sync_vertex_data_to_device :: (flight_frame_index: int, vertex_data: *Indexed_Buffer, did_transfer: *bool) -> bool {
    vertex_dirty, index_dirty: bool;
    for * vertex_data.vertex_regions {
        if it.dirty {
            bytes_in_use := it.storage.count * size_of(Vertex);
            memcpy(vertex_buffer_staging.mapped + it.offset, it.storage.data, bytes_in_use);
            vertex_dirty = true;
        }
    }
    for * vertex_data.index_regions {
        if it.dirty {
            bytes_in_use := it.storage.count * size_of(u32);
            memcpy(index_buffer_staging.mapped + it.offset, it.storage.data, bytes_in_use);
            index_dirty = true;
        }
    }

    if vertex_dirty || index_dirty {
        if !transfer_queue_begin(flight_frame_index) return false;
        if vertex_dirty {
            for * vertex_data.vertex_regions {
                if it.dirty {
                    bytes_in_use := it.storage.count * size_of(Vertex);
                    transfer_queue_copy_buffer_to_buffer(flight_frame_index, vertex_buffer_staging.buffer, vertex_buffer.buffer, bytes_in_use, xx it.offset);
                    it.dirty = false;
                }
            }
        }
        if index_dirty {
            for * vertex_data.index_regions {
                if it.dirty {
                    bytes_in_use := it.storage.count * size_of(u32);
                    memcpy(index_buffer_staging.mapped + it.offset, it.storage.data, bytes_in_use);
                    transfer_queue_copy_buffer_to_buffer(flight_frame_index, index_buffer_staging.buffer, index_buffer.buffer, bytes_in_use, xx it.offset);
                    it.dirty = false;
                }
            }
        }
        if !transfer_queue_submit(flight_frame_index) return false;
        did_transfer.* = true;
    }

    return true;
}

update_per_frame_data :: (flight_frame_index: int) {
    per_frame_data: Per_Frame_Data;

    per_frame_data.values.time = xx now;
    per_frame_data.values.window_size.x = xx window_size.width;
    per_frame_data.values.window_size.y = xx window_size.height;

    quat: Quaternion;
    set_from_axis_and_angle(*quat, Vector3.{ 0, 1, 0 }, xx now * to_radians(90));
    per_frame_data.model = identity_of(Matrix4);
    // per_frame_data.model = rotate(per_frame_data.model, quat);

    // x, y := get_mouse_pointer_position(window, false);
    per_frame_data.view = make_look_at_matrix(camera.position, camera.position + camera.forward, camera.up, false);
    per_frame_data.proj = make_projection_matrix(to_radians(camera.fov_deg), swapchain_extent.width / swapchain_extent.height.(float), 0.1, 1000, depth_range_01=true);
    // per_frame_data.proj._22 *= -1;  // swap the y.. cus idk why. ugh.
    //per_frame_data.proj._33 *= -1;  // swap the z.. to be +Z forward
    //per_frame_data.proj._34 *= -1;  // swap the z.. to be +Z forward
    //per_frame_data.proj._43 *= -1;  // swap the z.. to be +Z forward

    #if 0 {
        if !printed {
            push_context {
                context.print_style.default_format_float.width = 6;
                context.print_style.default_format_float.trailing_width = 3;
                context.print_style.default_format_float.zero_removal = .ONE_ZERO_AFTER_DECIMAL;
                context.print_style.struct_printer = my_math_struct_printer;
                log("swapchain_extent: %, %\n", swapchain_extent.width, swapchain_extent.height);
                log("per_frame_data.model\n%", per_frame_data.model);
                log("per_frame_data.view\n%", per_frame_data.view);
                log("per_frame_data.proj\n%", per_frame_data.proj);
                log("\n");
                printed = true;
            }
        }
    }

    // TODO: Does this need synchronization?? How?
    memcpy(uniform_buffers[flight_frame_index].mapped, *per_frame_data, size_of(Per_Frame_Data));
}

draw_frame :: (device: VkDevice) -> bool {
    flight_frame_index := frame_number % FRAMES_IN_FLIGHT;
    swapchain_image_semaphore_index := frame_number % swapchain_images.count;

    VK_CHECK(vkWaitForFences(device, 1, *frame_fences[flight_frame_index], VK_TRUE, U64_MAX));

    swapchain_image_index: u32;
    result := vkAcquireNextImageKHR(device, swapchain, U64_MAX,
        image_available_semaphores[swapchain_image_semaphore_index], VK_NULL_HANDLE,
        *swapchain_image_index);

    if result == .ERROR_OUT_OF_DATE_KHR {
        log("Recreating swapchain due to vkAcquireNextImageKHR result: %", result);
        recreated := recreate_swapchain();
        // present is not possible, even on success. wait until next frame.
        return recreated;
    } else if result == .SUBOPTIMAL_KHR {
        // present the suboptimal frame, then recreate the swapchain when vkQueueSubmit returns SUBOPTIMAL below
    } else {
        VK_CHECK(result, "vkAcquireNextImageKHR");
    }

    // Wait to reset the fence until here in case the swapchain had to get recreated, which
    // returns early preventing vkQueueSubmit from ever signaling the fence again. This seems
    // incredibly unlikely with double-buffering (since we use multiple fences), but could maybe
    // still happen in theory?
    VK_CHECK(vkResetFences(device, 1, *frame_fences[flight_frame_index]));
    VK_CHECK(vkResetCommandPool(device, transfer_command_pools[flight_frame_index], 0));
    set_object_name(transfer_command_buffers[flight_frame_index], tprint("Transfer Command Buffer #%", flight_frame_index));  // resetting the pool clears the buffer names.. -_-
    destroy_buffer(*texture_image_staging);  // todo: if we make this an array, we would only free things if they're still in the array..
    VK_CHECK(vkResetCommandPool(device, render_command_pools[flight_frame_index], 0));
    set_object_name(render_command_buffers[flight_frame_index], tprint("Render Command Buffer #%", flight_frame_index));  // resetting the pool clears the buffer names.. -_-

    push_dynamic_mesh_data();
    log_fps();

    did_transfer := false;
    if !sync_vertex_data_to_device(flight_frame_index, *vertex_data, *did_transfer) return false;
    update_per_frame_data(flight_frame_index);

    command_buffer := render_command_buffers[flight_frame_index];

    begin_info := VkCommandBufferBeginInfo.{
        flags = .ONE_TIME_SUBMIT_BIT  // will be immediately reused after submission (due to double/triple buffering)
    };
    VK_CHECK(vkBeginCommandBuffer(command_buffer, *begin_info));

    // // Clear frame.
    // subresource_range := VkImageSubresourceRange.{
    //     aspectMask     = .COLOR_BIT,
    //     baseMipLevel   = 0,
    //     levelCount     = VK_REMAINING_MIP_LEVELS,
    //     baseArrayLayer = 0,
    //     layerCount     = VK_REMAINING_ARRAY_LAYERS,
    // };

    // // Change layout of image to be optimal for clearing
    // image_memory_barrier := VkImageMemoryBarrier.{
    //     srcAccessMask       = 0,
    //     dstAccessMask       = .TRANSFER_WRITE_BIT,
    //     oldLayout           = .UNDEFINED,
    //     newLayout           = .TRANSFER_DST_OPTIMAL,
    //     srcQueueFamilyIndex = queue_family_index,
    //     dstQueueFamilyIndex = queue_family_index,
    //     image               = swapchain_images[swapchain_image_index],
    //     subresourceRange    = subresource_range,
    // };

    // vkCmdPipelineBarrier(command_buffer, .TRANSFER_BIT, .TRANSFER_BIT, 0, 0, null, 0, null,
    //     1, *image_memory_barrier);

    clear_color := VkClearColorValue.{ _float32=SKY_BLUE_LINEAR.component };

    // vkCmdClearColorImage(command_buffer, swapchain_images[swapchain_image_index],
    //     .TRANSFER_DST_OPTIMAL, *clear_color, 1, *subresource_range);

    // // Change layout of image to be optimal for presenting
    // image_memory_barrier.srcAccessMask = .TRANSFER_WRITE_BIT;
    // image_memory_barrier.dstAccessMask = .MEMORY_READ_BIT;
    // image_memory_barrier.oldLayout     = .TRANSFER_DST_OPTIMAL;
    // image_memory_barrier.newLayout     = .PRESENT_SRC_KHR;
    // vkCmdPipelineBarrier(command_buffer, .TRANSFER_BIT, .BOTTOM_OF_PIPE_BIT,
    //     0, 0, null, 0, null, 1, *image_memory_barrier);

    // note: must match order of RenderPass attachments (color, depth)
    clear_values := VkClearValue.[
        { color=clear_color },
        { depthStencil = VkClearDepthStencilValue.{ depth=1.0, stencil=0 } },
    ];

    render_pass_begin_info := VkRenderPassBeginInfo.{
        renderPass = render_pass,
        framebuffer = framebuffers[swapchain_image_index],
        renderArea.extent = swapchain_extent,
        clearValueCount = clear_values.count,
        pClearValues = clear_values.data,
    };
    vkCmdBeginRenderPass(command_buffer, *render_pass_begin_info, .INLINE);
    {
        vkCmdBindPipeline(command_buffer, .GRAPHICS, graphics_pipeline);

        viewport := VkViewport.{
            x        = 0.0,
            y        = swapchain_extent.height.(float),
            width    = swapchain_extent.width.(float),
            height   = -swapchain_extent.height.(float),
            minDepth = 0.0,
            maxDepth = 1.0,
        };
        vkCmdSetViewport(command_buffer, 0, 1, *viewport);

        scissor := VkRect2D.{ extent=swapchain_extent };
        vkCmdSetScissor(command_buffer, 0, 1, *scissor);

        vkCmdBindDescriptorSets(command_buffer, .GRAPHICS, pipeline_layout, 0, 1, *descriptor_sets[flight_frame_index], 0, null);
        vkCmdBindVertexBuffers(command_buffer, 0, 1, *vertex_buffer.buffer, VkDeviceSize.[xx 0].data);
        vkCmdBindIndexBuffer(command_buffer, index_buffer.buffer, 0, .UINT32);

        topology: VkPrimitiveTopology;
        for vertex_data.vertex_regions {
            want_topo := vertex_data.topologies[it_index];
            if it_index == 0 || want_topo != topology {
                topology = want_topo;
                vkCmdSetPrimitiveTopology(command_buffer, topology);
                vkCmdSetPrimitiveRestartEnable(command_buffer, ifx topology == .TRIANGLE_STRIP then VK_TRUE else VK_FALSE);
            }

            vkCmdDrawIndexed(command_buffer,
                indexCount    = xx vertex_data.index_regions[it_index].storage.count,
                instanceCount = 1,
                firstIndex    = xx (vertex_data.index_regions[it_index].offset / size_of(u32)),
                vertexOffset  = xx (vertex_data.vertex_regions[it_index].offset / size_of(Vertex)),
                firstInstance = 0);
        }
    }
    vkCmdEndRenderPass(command_buffer);

    VK_CHECK(vkEndCommandBuffer(command_buffer));

    wait_semaphores: [] VkSemaphore = .[
        image_available_semaphores[swapchain_image_semaphore_index],
        transfer_finished_semaphores[flight_frame_index],
    ];
    wait_dst_stage_masks: [] VkPipelineStageFlags = .[
        .COLOR_ATTACHMENT_OUTPUT_BIT,
        .VERTEX_INPUT_BIT,
    ];
    if !did_transfer {
        wait_semaphores.count -= 1;
        wait_dst_stage_masks.count -= 1;
    }

    submit_info := VkSubmitInfo.{
        waitSemaphoreCount   = xx wait_semaphores.count,
        pWaitSemaphores      = wait_semaphores.data,
        pWaitDstStageMask    = wait_dst_stage_masks.data,
        commandBufferCount   = 1,
        pCommandBuffers      = *command_buffer,
        signalSemaphoreCount = 1,
        pSignalSemaphores    = *render_finished_semaphores[swapchain_image_semaphore_index],
    };
    VK_CHECK(vkQueueSubmit(render_queue, 1, *submit_info, frame_fences[flight_frame_index]));

    present_info := VkPresentInfoKHR.{
        waitSemaphoreCount = 1,
        pWaitSemaphores    = *render_finished_semaphores[swapchain_image_semaphore_index],
        swapchainCount     = 1,
        pSwapchains        = *swapchain,
        pImageIndices      = *swapchain_image_index,
     // pResults           = *VkResult  // only useful when there's multiple swapchains
    };
    result = vkQueuePresentKHR(render_queue, *present_info);

    wants_recreate := false;
    if result == .ERROR_OUT_OF_DATE_KHR || result == .SUBOPTIMAL_KHR {
        wants_recreate = true;
    } else {
        VK_CHECK(result, "vkQueuePresentKHR");
    }

    is_wrong_size := swapchain_is_wrong_size();
    if wants_recreate || is_wrong_size {
        log("Recreating swapchain due to vkQueuePresentKHR result: %, is_wrong_size: %", result, is_wrong_size);
        if !recreate_swapchain() return false;
    }

    return true;
}

offset_of :: ($T: Type, $member: string) -> int {
    for type_info(T).members {
        if it.name == member return it.offset_in_bytes;
    }

    assert(false, "Type '%' does not have member '%'", T, member);
    return -1;
}

my_print_matrix :: (builder: *String_Builder, any: Any, user_data: *void) -> bool {
    ti := any.type;
    assert(ti.type == .STRUCT);

    tis := cast(*Type_Info_Struct) ti;

    coef_member: *Type_Info_Struct_Member;
    is_matrix := false;
    for * tis.members {
        if it.name == "IsMatrixFromMathModule"  is_matrix = true;  // @Robustness: Could do this better!
        else if it.name == "coef"  coef_member = it;
    }

    if !is_matrix   return false;
    if !coef_member return false;

    if coef_member.type.type != .ARRAY return false;

    tia_outer := cast(*Type_Info_Array) coef_member.type;
    if tia_outer.element_type.type != .ARRAY return false;

    tia_inner := cast(*Type_Info_Array) tia_outer.element_type;

    I := tia_inner.array_count;
    J := tia_outer.array_count;

    if I < 0 return false;
    if J < 0 return false;

    p := cast(*float) any.value_pointer;
    for j: 0..J-1 {
        append(builder, "(");

        for i: 0..I-1 {
            print_to_builder(builder, "%", p.*);
            if i < I-1 append(builder, ", ");
            p += 1;
        }

        append(builder, ")");
        if j < J-1 append(builder, "\n");
    }

    return true;
}

my_math_struct_printer :: (builder: *String_Builder, any: Any, user_data: *void) -> bool {
    ti := any.type;
    if ti == type_info(Vector2) {
        v := cast(*Vector2) any.value_pointer;
        print_to_builder(builder, "(%, %)", v.x, v.y);
        return true;
    } else if ti == type_info(Vector3) {
        v := cast(*Vector3) any.value_pointer;
        print_to_builder(builder, "(%, %, %)", v.x, v.y, v.z);
        return true;
    } else if ti == type_info(Vector4) {
        v := cast(*Vector4) any.value_pointer;
        print_to_builder(builder, "(%, %, %, %)", v.x, v.y, v.z, v.w);
        return true;
    } else if (ti.type == .STRUCT) && my_print_matrix(builder, any, user_data) {
        return true;
    }

    return false;
}

vkCreateDebugReportCallbackEXT: PFN_vkCreateDebugReportCallbackEXT;
vkDestroyDebugReportCallbackEXT: PFN_vkDestroyDebugReportCallbackEXT;

vkCmdBeginDebugUtilsLabelEXT: PFN_vkCmdBeginDebugUtilsLabelEXT;
vkCmdEndDebugUtilsLabelEXT: PFN_vkCmdEndDebugUtilsLabelEXT;
vkCmdInsertDebugUtilsLabelEXT: PFN_vkCmdInsertDebugUtilsLabelEXT;
vkCreateDebugUtilsMessengerEXT: PFN_vkCreateDebugUtilsMessengerEXT;
vkDestroyDebugUtilsMessengerEXT: PFN_vkDestroyDebugUtilsMessengerEXT;
vkQueueBeginDebugUtilsLabelEXT: PFN_vkQueueBeginDebugUtilsLabelEXT;
vkQueueEndDebugUtilsLabelEXT: PFN_vkQueueEndDebugUtilsLabelEXT;
vkQueueInsertDebugUtilsLabelEXT: PFN_vkQueueInsertDebugUtilsLabelEXT;
vkSetDebugUtilsObjectNameEXT: PFN_vkSetDebugUtilsObjectNameEXT;
vkSetDebugUtilsObjectTagEXT: PFN_vkSetDebugUtilsObjectTagEXT;
vkSubmitDebugUtilsMessageEXT: PFN_vkSubmitDebugUtilsMessageEXT;

_set_object_name_helper :: (object_type: VkObjectType) #expand {
    assert(device != null);
    if vkSetDebugUtilsObjectNameEXT {
        name := tprint("@ %", `name);
        result := vkSetDebugUtilsObjectNameEXT(device, VkDebugUtilsObjectNameInfoEXT.[{ objectType=object_type, objectHandle=xx `object, pObjectName=name.data }].data);
        if result != .SUCCESS {
            log_error("set_object_name failed for object_type: %", object_type);
        }
    }
}
set_object_name :: inline (object: VkInstance           , name: string) { #if DEBUG { _set_object_name_helper(.INSTANCE             ); } }
set_object_name :: inline (object: VkPhysicalDevice     , name: string) { #if DEBUG { _set_object_name_helper(.PHYSICAL_DEVICE      ); } }
set_object_name :: inline (object: VkDevice             , name: string) { #if DEBUG { _set_object_name_helper(.DEVICE               ); } }
set_object_name :: inline (object: VkQueue              , name: string) { #if DEBUG { _set_object_name_helper(.QUEUE                ); } }
set_object_name :: inline (object: VkSemaphore          , name: string) { #if DEBUG { _set_object_name_helper(.SEMAPHORE            ); } }
set_object_name :: inline (object: VkCommandBuffer      , name: string) { #if DEBUG { _set_object_name_helper(.COMMAND_BUFFER       ); } }
set_object_name :: inline (object: VkFence              , name: string) { #if DEBUG { _set_object_name_helper(.FENCE                ); } }
set_object_name :: inline (object: VkDeviceMemory       , name: string) { #if DEBUG { _set_object_name_helper(.DEVICE_MEMORY        ); } }
set_object_name :: inline (object: VkBuffer             , name: string) { #if DEBUG { _set_object_name_helper(.BUFFER               ); } }
set_object_name :: inline (object: VkImage              , name: string) { #if DEBUG { _set_object_name_helper(.IMAGE                ); } }
set_object_name :: inline (object: VkEvent              , name: string) { #if DEBUG { _set_object_name_helper(.EVENT                ); } }
set_object_name :: inline (object: VkQueryPool          , name: string) { #if DEBUG { _set_object_name_helper(.QUERY_POOL           ); } }
set_object_name :: inline (object: VkBufferView         , name: string) { #if DEBUG { _set_object_name_helper(.BUFFER_VIEW          ); } }
set_object_name :: inline (object: VkImageView          , name: string) { #if DEBUG { _set_object_name_helper(.IMAGE_VIEW           ); } }
set_object_name :: inline (object: VkShaderModule       , name: string) { #if DEBUG { _set_object_name_helper(.SHADER_MODULE        ); } }
set_object_name :: inline (object: VkPipelineCache      , name: string) { #if DEBUG { _set_object_name_helper(.PIPELINE_CACHE       ); } }
set_object_name :: inline (object: VkPipelineLayout     , name: string) { #if DEBUG { _set_object_name_helper(.PIPELINE_LAYOUT      ); } }
set_object_name :: inline (object: VkRenderPass         , name: string) { #if DEBUG { _set_object_name_helper(.RENDER_PASS          ); } }
set_object_name :: inline (object: VkPipeline           , name: string) { #if DEBUG { _set_object_name_helper(.PIPELINE             ); } }
set_object_name :: inline (object: VkDescriptorSetLayout, name: string) { #if DEBUG { _set_object_name_helper(.DESCRIPTOR_SET_LAYOUT); } }
set_object_name :: inline (object: VkSampler            , name: string) { #if DEBUG { _set_object_name_helper(.SAMPLER              ); } }
set_object_name :: inline (object: VkDescriptorPool     , name: string) { #if DEBUG { _set_object_name_helper(.DESCRIPTOR_POOL      ); } }
set_object_name :: inline (object: VkDescriptorSet      , name: string) { #if DEBUG { _set_object_name_helper(.DESCRIPTOR_SET       ); } }
set_object_name :: inline (object: VkFramebuffer        , name: string) { #if DEBUG { _set_object_name_helper(.FRAMEBUFFER          ); } }
set_object_name :: inline (object: VkCommandPool        , name: string) { #if DEBUG { _set_object_name_helper(.COMMAND_POOL         ); } }
set_object_name :: inline (object: VkSurfaceKHR         , name: string) { #if DEBUG { _set_object_name_helper(.SURFACE_KHR          ); } }
set_object_name :: inline (object: VkSwapchainKHR       , name: string) { #if DEBUG { _set_object_name_helper(.SWAPCHAIN_KHR        ); } }

show_cursor :: inline ()
{
    #if OS == .WINDOWS
    {
        win32 :: #import "Windows";
        win32.ShowCursor (1);
    }
    else
    {
        // @Todo!
    }
}

hide_cursor :: inline ()
{
    #if OS == .WINDOWS
    {
        win32 :: #import "Windows";
        win32.ShowCursor (0);
    }
    else
    {
        // @Todo!
    }
}

set_mouse_pointer_position :: inline (x : int, y : int)
{
    #if OS == .WINDOWS
    {
        // Windows module does not have SetCursorPos
        // win32 :: #import "Windows";
        // win32.SetCursorPos (xx x, xx y);
        // Hugh...
        user32 :: #library,system "User32";
        SetCursorPos :: (x : s32, y : s32) -> s32 #foreign user32;
        SetCursorPos (xx x, xx y);
    }
    else
    {
        // @Todo!
    }
}

#import "Basic";
#import "Math";
#import "String";
#import "System";
#import "File";

#import "Print_Vars";
#import "Lumberjack"()(WIN32_MSGBOX_ON_ERROR=true);

#import "Window_Creation";
#import "Input";
#import "vulkan-bindings";
#import "stb_image";
#import "Srgb";
#import "PCG";

#if OS ==.WINDOWS {
    #import "Windows";
    #run {
        WR :: #import "Windows_Resources";
        WR.disable_runtime_console();
    }
}

#load "color.jai";
