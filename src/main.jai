// This started life as an example written by the compiler team, that used GLFW.
// It was then simplified by Hamad Almamari so that it didn't require GLFW.
// Modifications licensed under the MIT License.

// I did a little bit more cosmetic burnishing, but we haven't looked at this code
// seriously, so, we make no representation that
// this is good code or shows the idiomatic way to do things.

// This example currently only compiles on Windows.

// Good reference:
// https://renderdoc.org/vulkan-in-30-minutes.html

// Good examples:
// https://sopyer.github.io/b/post/minimal-vulkan-sample/
// https://sopyer.github.io/b/post/static-dynamic-geometry-vulkan/

// GLVW Vulkan guide:
// https://www.glfw.org/docs/latest/vulkan_guide.html

// Not so great tutorial:
// https://vulkan-tutorial.com/Drawing_a_triangle/Setup/Base_code

// Using RTX from Vulkan:
// https://iorange.github.io/

#import "Basic";
#import "Vulkan";
#import "Math";
#import "File";

#import "Window_Creation";
#import "Input";
#if OS ==.WINDOWS {
    #import "Windows";
}

#import "Print_Vars";

DEBUG :: true;

debug_callback_handle: VkDebugReportCallbackEXT;

width: u32 = 640;
height: u32 = 480;

physical_device: VkPhysicalDevice;
queue_family_index: u32;
queue: VkQueue;

MAX_PRESENT_MODE_COUNT :: 6; // At the moment in spec
surface_format: VkSurfaceFormatKHR;
swapchain: VkSwapchainKHR;
swapchain_images: [] VkImage;
swapchain_image_views: [] VkImageView;

MAX_QUEUED_FRAMES :: 2;
frame_index := 0;
command_pool: VkCommandPool;
command_buffers: [MAX_QUEUED_FRAMES] VkCommandBuffer;
image_available_semaphores: [MAX_QUEUED_FRAMES] VkSemaphore;
render_finished_semaphores: [MAX_QUEUED_FRAMES] VkSemaphore;
frame_fences: [MAX_QUEUED_FRAMES] VkFence; // Create with VK_FENCE_CREATE_SIGNALED_BIT.

#import "String";
#import "System";
#import "Lumberjack";

main :: () {
    executable_path := path_strip_filename(get_path_of_running_executable());
    set_working_directory(executable_path);

    lumberjack_init("log.txt");
    defer lumberjack_deinit();

    window := create_window(xx width, xx height, "3d");

    context.lumberjack.log_source = "Vulkan";

    #if DEBUG {
        log_available_vulkan_extensions();
        log_available_vulkan_instance_layers();
    }

    instance := create_instance();
    if !instance return;
    defer destroy_instance(instance);

    surface := create_surface(instance, window);
    if !surface return;
    defer destroy_surface(instance, surface);

    device := create_device(instance, surface);
    if !device return;
    defer destroy_device(device);

    if !create_swapchain_and_image_views(surface, device) return;
    defer destroy_swapchain_and_image_views(device, swapchain);

    if !create_graphics_pipeline(device) return;
    defer destroy_graphics_pipeline();

    if !create_command_pool_and_barriers(device) return; 
    defer destroy_command_pool_and_barriers(device);

    context.lumberjack.log_source = "";

    quit := false;
    while !quit {
        update_window_events();

        for events_this_frame {
            if it.type == {
                case .QUIT; quit = true;
                case .KEYBOARD;
                    if !it.modifier_flags.packed {
                        if it.key_code == {
                            case .ESCAPE; quit = true;
                        }
                    }
            }
        }

        if !draw_frame(device) break;

        reset_temporary_storage();
    }
}

VK_CHECK :: (result: VkResult, desc := "", loc := #caller_location, call := #caller_code) #expand {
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
        `return false;
    }
}

error_callback :: (error: s32, description: *u8) #c_call {
    push_context {
        lumberjack_remap_context("Vulkan Error");
        log_error("Vulkan error %: %", error, to_string(description));
    }
}

debug_callback :: (flags: VkDebugReportFlagsEXT, objType: VkDebugReportObjectTypeEXT, obj: u64,
    location: u64, code: s32, layerPrefix: *u8, msg: *u8, userData: *void) -> VkBool32 #c_call
{
    push_context {
        lumberjack_remap_context("Vulkan Debug");
        // TODO: Log more params
        log("%", to_string(msg));
    }
    return VK_FALSE;
}

log_available_vulkan_extensions :: () {
    log("Enumerating instance extensions.");

    extensions, result := vkEnumerateInstanceExtensionProperties(null,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating instance extensions returned INCOMPLETE on second query. Continuing anyway.");
    } else if result != .SUCCESS {
        log_error("Failed to enumerate instance extensions: %.", result);
        return;
    }

    log("Found % instance extensions:", extensions.count);
    for extensions {
        log("    % (v%)", to_string(it.extensionName.data), it.specVersion);
    }
}

log_available_vulkan_instance_layers :: () {
    log("Enumerating instance layers.");

    instance_layers, result := vkEnumerateInstanceLayerProperties(,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating instance layers returned INCOMPLETE on second query. Continuing anyway.");
    } else if result != .SUCCESS {
        log_error("Failed to enumerate instance layers: %.", result);
        return;
    }

    log("Found % instance layers:", instance_layers.count);
    for instance_layers {
        log("    (spec v.%, impl v.%) % \"%\"", it.specVersion, it.implementationVersion,
            to_string(it.layerName), to_string(it.description));
    }
}

create_instance :: () -> VkInstance {
    // Application Info
    app_info := VkApplicationInfo.{
        pApplicationName   = "Vulkan example",
        applicationVersion = VK_MAKE_VERSION(1, 0, 0),
        pEngineName        = "No Engine",
        engineVersion      = VK_MAKE_VERSION(1, 0, 0),
        apiVersion         = VK_API_VERSION_1_0,
    };

    // Create Vulkan Instance
    extensions: [..] *u8;
    extensions.allocator = temp;
    array_add(*extensions, VK_KHR_SURFACE_EXTENSION_NAME.data);
    #if DEBUG {
        array_add(*extensions, VK_EXT_DEBUG_REPORT_EXTENSION_NAME.data);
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

    #if DEBUG {
        debug_create_info := create_info;
        debug_create_info.enabledLayerCount = 1;
        // debug_create_info.ppEnabledLayerNames = *u8.["VK_LAYER_LUNARG_standard_validation"].data;  // deprecated
        debug_create_info.ppEnabledLayerNames = *u8.["VK_LAYER_KHRONOS_validation"].data;

        instance: VkInstance;
        result := vkCreateInstance(*debug_create_info, null, *instance);

        if result == .SUCCESS {
            vkCreateDebugReportCallbackEXT := vkGetInstanceProcAddr(instance, "vkCreateDebugReportCallbackEXT").(PFN_vkCreateDebugReportCallbackEXT);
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
            result = vkCreateInstance(*create_info, null, *instance);
        }
    }

    if result != .SUCCESS {
        // TODO: if result == .VK_ERROR_EXTENSION_NOT_PRESENT then call vkEnumerateInstanceExtensionProperties() and compare to report which one does not exist
        // TODO: if result == .VK_ERROR_LAYER_NOT_PRESENT then call vkEnumerateInstanceLayerProperties() and compare to report which one does not exist
        log_error("Instance creation failed: %", result);
        return null;
    }
    return instance;
}

destroy_instance :: (instance: VkInstance) {
    #if DEBUG {
        if debug_callback_handle {
            vkDestroyDebugReportCallbackEXT := vkGetInstanceProcAddr(instance, "vkDestroyDebugReportCallbackEXT").(PFN_vkDestroyDebugReportCallbackEXT);
            if vkDestroyDebugReportCallbackEXT {
                vkDestroyDebugReportCallbackEXT(instance, debug_callback_handle, null);
            }
        }
    }
    vkDestroyInstance(instance, null);
}

create_surface :: (instance: VkInstance, window: Window_Type) -> surface: VkSurfaceKHR {
    #if OS == .WINDOWS {
        create_info := VkWin32SurfaceCreateInfoKHR.{
            hinstance = GetModuleHandleW(null),
            hwnd = window,
        };
        surface: VkSurfaceKHR;
        result := vkCreateWin32SurfaceKHR(instance, *create_info, null, *surface);
    } else {
        // TODO: Non-Windows version
        log_error("Unsupported OS: %", OS);
        return null;
    }

    if result != .SUCCESS {
        log("Surface creation failed: %.", result);
        return null;
    }
    return surface;
}

destroy_surface :: (instance: VkInstance, surface: VkSurfaceKHR) {
    vkDestroySurfaceKHR(instance, surface, null);
}

create_device :: (instance: VkInstance, surface: VkSurfaceKHR) -> VkDevice {
    log("Enumerating physical devices.");

    physical_devices, result := vkEnumeratePhysicalDevices(instance,, temp);
    if result == .INCOMPLETE {
        log_warning("Enumerating physical devices returned INCOMPLETE on second query. Continuing anyway.");
    } else if result != .SUCCESS {
        log_error("Failed to enumerate physical devices: %.", result);
        return null;
    }

    log("Found % physical device(s).", physical_devices.count);

    // Find a queue family that can present on this device/surface
    for it_physical_device: physical_devices {
        queue_families := vkGetPhysicalDeviceQueueFamilyProperties(it_physical_device,, temp);

        log("Physical device #% supports % queues families.", it_index, queue_families.count);

        #if DEBUG {
            log("Queue families:");
            for queue_families {
                log("    Queue family #%:\n%", it_index, it);
            }
        }

        for queue_families {
            present_supported := VK_FALSE;
            vkGetPhysicalDeviceSurfaceSupportKHR(it_physical_device, xx it_index, surface, *present_supported);

            if !physical_device && present_supported && (it.queueFlags & .GRAPHICS_BIT) {
                physical_device = it_physical_device;
                queue_family_index = xx it_index;
                log("Queue family #% supports present and graphics.", it_index);
                if DEBUG {
                    log("Queue family #%:\n%", it_index, it);
                }
                break it_physical_device;
            }
        }
    }

    // Create a logical device and queue
    queue_create_info := VkDeviceQueueCreateInfo.{
        queueFamilyIndex = queue_family_index,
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
        pEnabledFeatures = null,
    };

    device: VkDevice;
    result = vkCreateDevice(physical_device, *device_create_info, null, *device);

    if result != .SUCCESS {
        log_error("Device creation failed: %.", result);
        return null;
    }

    vkGetDeviceQueue(device, queue_family_index, queueIndex=0, *queue);
    return device;
}

destroy_device :: (device: VkDevice) {
    vkDestroyDevice(device, null);
}

create_swapchain_and_image_views :: (surface: VkSurfaceKHR, device: VkDevice) -> bool {
    // Use first available format
    surface_format.format = .B8G8R8A8_UNORM;
    surface_formats, result := vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface,, temp);
    if result == .SUCCESS && surface_formats[0].format != .UNDEFINED {
        surface_format.format = surface_formats[0].format;
    } else {
        log_warning("Querying physical device surface formats failed: %. Falling back on B8G8R8A8_UNORM.", result);
    }

    // Use mailbox if possible, otherwise FIFO
    present_mode: VkPresentModeKHR = .FIFO_KHR;
    swapchain_image_count: u32 = 2;

    present_modes:, result = vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface,, temp);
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
    VK_CHECK(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface, *surface_capabilities));

    swapchain_extent := surface_capabilities.currentExtent;
    if swapchain_extent.width == U32_MAX {
        swapchain_extent.width = clamp(
            width,
            surface_capabilities.minImageExtent.width,
            surface_capabilities.maxImageExtent.width);
        swapchain_extent.height = clamp(
            height,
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
        preTransform     = surface_capabilities.currentTransform,
        compositeAlpha   = .OPAQUE_BIT_KHR,
        presentMode      = present_mode,
        clipped          = VK_TRUE,
    };
    VK_CHECK(vkCreateSwapchainKHR(device, *swapchain_create_info, null, *swapchain));

    swapchain_images, result = vkGetSwapchainImagesKHR(device, swapchain);
    if result != .SUCCESS {
        log_error("Querying swapchain images failed: %", result);
        return false;
    }

    image_view_create_info := VkImageViewCreateInfo.{
        viewType = ._2D,
        format = swapchain_create_info.imageFormat,
        subresourceRange = .{
            aspectMask = .COLOR_BIT,
            baseMipLevel = 0,
            levelCount = 1,
            baseArrayLayer = 0,
            layerCount = 1,
        },
        components = .{
            r = .IDENTITY,
            g = .IDENTITY,
            b = .IDENTITY,
            a = .IDENTITY,
        }
    };

    swapchain_image_views = NewArray(swapchain_images.count, VkImageView, initialized=false);
    for swapchain_images {
        image_view_create_info.image = it;
        result = vkCreateImageView(device, *image_view_create_info, null, *swapchain_image_views[it_index]);
        if result != .SUCCESS {
            log_error("Failed to create swapchain image view #%: %", it_index, result);
            return false;
        }
    }

    return true;
}

destroy_swapchain_and_image_views :: (device: VkDevice, swapchain: VkSwapchainKHR) {
    vkDestroySwapchainKHR(device, swapchain, null);
}

create_shader_module :: (device: VkDevice, filepath: string) -> success: bool, result: VkShaderModule = null {
    shader_data, success := read_entire_file(filepath);
    if !success {
        log_error("Failed to load shader: %", filepath);
        return false;
    }
    defer free(shader_data);

    log("Loaded shader: % (% bytes)", filepath, shader_data.count);

    shader_module_create_info := VkShaderModuleCreateInfo.{
        codeSize = xx shader_data.count,
        pCode = xx shader_data.data
    };

    shader_module: VkShaderModule;
    VK_CHECK(vkCreateShaderModule(device, *shader_module_create_info, null, *shader_module));
    return true, shader_module;
}

create_graphics_pipeline :: (device: VkDevice) -> bool {
    success, shader_module := create_shader_module(device, "assets/shaders/shader.spv");
    if !success return false;
    defer vkDestroyShaderModule(device, shader_module, null);

    vert_pipeline_shader_stage_create_info := VkPipelineShaderStageCreateInfo.{
        stage = .VERTEX_BIT,
        module = shader_module,
        pName = "vertMain",
        // pSpecializationInfo = *specialization_info,  // for specifying shader constants; not used here
    };

    frag_pipeline_shader_stage_create_info := VkPipelineShaderStageCreateInfo.{
        stage = .FRAGMENT_BIT,
        module = shader_module,
        pName = "fragMain",
        // pSpecializationInfo = *specialization_info,  // for specifying shader constants; not used here
    };

    pipeline_shader_stages := VkPipelineShaderStageCreateInfo.[
        vert_pipeline_shader_stage_create_info,
        frag_pipeline_shader_stage_create_info
    ];

    dynamic_states := VkDynamicState.[ .VIEWPORT, .SCISSOR, .BLEND_CONSTANTS ];
    pipeline_dynamic_state_create_info := VkPipelineDynamicStateCreateInfo.{
        dynamicStateCount = dynamic_states.count,
        pDynamicStates = dynamic_states.data,
    };

    graphics_pipeline_create_info := VkGraphicsPipelineCreateInfo.{
        // flags               =  VkPipelineCreateFlags,
        stageCount          = pipeline_shader_stages.count,
        pStages             = pipeline_shader_stages.data,
        // pVertexInputState   = *VkPipelineVertexInputStateCreateInfo,
        // pInputAssemblyState = *VkPipelineInputAssemblyStateCreateInfo,
        // pTessellationState  = *VkPipelineTessellationStateCreateInfo,
        // pViewportState      = *VkPipelineViewportStateCreateInfo,
        // pRasterizationState = *VkPipelineRasterizationStateCreateInfo,
        // pMultisampleState   = *VkPipelineMultisampleStateCreateInfo,
        // pDepthStencilState  = *VkPipelineDepthStencilStateCreateInfo,
        // pColorBlendState    = *VkPipelineColorBlendStateCreateInfo,
        pDynamicState       = *pipeline_dynamic_state_create_info,
        // layout              =  VkPipelineLayout,
        // renderPass          =  VkRenderPass,
        // subpass             =  u32,
        // basePipelineHandle  =  VkPipeline,
        // basePipelineIndex   =  s32,
    };

    return true;
}

destroy_graphics_pipeline :: () {

}

create_command_pool_and_barriers :: (device: VkDevice) -> bool {
    log("create_command_pool_and_barriers");

    command_pool_create_info := VkCommandPoolCreateInfo.{
        flags            = .RESET_COMMAND_BUFFER_BIT,
        queueFamilyIndex = queue_family_index,
    };
    VK_CHECK(vkCreateCommandPool(device, *command_pool_create_info, null, *command_pool));

    command_buffer_allocate_info := VkCommandBufferAllocateInfo.{
        commandPool        = command_pool,
        level              = .PRIMARY,
        commandBufferCount = MAX_QUEUED_FRAMES,
    };
    VK_CHECK(vkAllocateCommandBuffers(device, *command_buffer_allocate_info, command_buffers.data));

    semaphore_create_info: VkSemaphoreCreateInfo;
    VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, *image_available_semaphores[0]));
    VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, *image_available_semaphores[1]));
    VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, *render_finished_semaphores[0]));
    VK_CHECK(vkCreateSemaphore(device, *semaphore_create_info, null, *render_finished_semaphores[1]));

    fence_create_info := VkFenceCreateInfo.{
        flags = .SIGNALED_BIT,
    };
    VK_CHECK(vkCreateFence(device, *fence_create_info, null, *frame_fences[0]));
    VK_CHECK(vkCreateFence(device, *fence_create_info, null, *frame_fences[1]));

    return true;
}

destroy_command_pool_and_barriers :: (device: VkDevice) {
    log("destroy_command_pool_and_barriers");

    result := vkDeviceWaitIdle(device);
    if result != .SUCCESS {
        log_warning("Device wait idle failed: %. Will try to destroy command pool and barriers anyway.", result);
    }

    vkDestroyFence(device, frame_fences[0], null);
    vkDestroyFence(device, frame_fences[1], null);
    vkDestroySemaphore(device, render_finished_semaphores[0], null);
    vkDestroySemaphore(device, render_finished_semaphores[1], null);
    vkDestroySemaphore(device, image_available_semaphores[0], null);
    vkDestroySemaphore(device, image_available_semaphores[1], null);
    vkDestroyCommandPool(device, command_pool, null);
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// vvvv CONTINUE HERE vvvv
////////////////////////////////////////////////////////////////////////////////////////////////////

draw_frame :: (device: VkDevice) -> bool {
    //log("Frame %", frame_index);

    frame_index += 1;
    index := frame_index % MAX_QUEUED_FRAMES;
    VK_CHECK(vkWaitForFences(device, 1, *frame_fences[index], VK_TRUE, U64_MAX));
    VK_CHECK(vkResetFences(device, 1, *frame_fences[index]));

    swapchain_image_index: u32;
    VK_CHECK(vkAcquireNextImageKHR(device, swapchain, U64_MAX, image_available_semaphores[index],
        VK_NULL_HANDLE, *swapchain_image_index));

    //TODO: Investigate https://docs.vulkan.org/spec/latest/chapters/pipelines.html#pipelines-cache

    begin_info := VkCommandBufferBeginInfo.{
        flags = .ONE_TIME_SUBMIT_BIT
    };
    VK_CHECK(vkBeginCommandBuffer(command_buffers[index], *begin_info));

    // @@ ...


    // Clear frame.
    subresource_range := VkImageSubresourceRange.{
        aspectMask     = .COLOR_BIT,
        baseMipLevel   = 0,
        levelCount     = VK_REMAINING_MIP_LEVELS,
        baseArrayLayer = 0,
        layerCount     = VK_REMAINING_ARRAY_LAYERS,
    };

    // Change layout of image to be optimal for clearing
    image_memory_barrier := VkImageMemoryBarrier.{
        srcAccessMask       = 0,
        dstAccessMask       = .TRANSFER_WRITE_BIT,
        oldLayout           = .UNDEFINED,
        newLayout           = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = queue_family_index,
        dstQueueFamilyIndex = queue_family_index,
        image               = swapchain_images[swapchain_image_index],
        subresourceRange    = subresource_range,
    };

    vkCmdPipelineBarrier(command_buffers[index], .TRANSFER_BIT, .TRANSFER_BIT, 0, 0, null, 0, null,
        1, *image_memory_barrier);

    clear_color: VkClearColorValue;
    {
        // Pick a color with which to clear the screen.
        color1 := Vector4.{1,  1, 0, 1};
        color2 := Vector4.{.15, 0, 1, 1};

        now := seconds_since_init();
        t := cos(cast(float) now) * .3 + .7;
        Clamp(*t, 0, 1);
        color := lerp(color1, color2, t);
        clear_color._float32 = color.component;
        // clear_color._float32 = float.[1, 1, 0, 1];
    }

    vkCmdClearColorImage(command_buffers[index], swapchain_images[swapchain_image_index],
        .TRANSFER_DST_OPTIMAL, *clear_color, 1, *subresource_range);

    // Change layout of image to be optimal for presenting
    image_memory_barrier.srcAccessMask = .TRANSFER_WRITE_BIT;
    image_memory_barrier.dstAccessMask = .MEMORY_READ_BIT;
    image_memory_barrier.oldLayout     = .TRANSFER_DST_OPTIMAL;
    image_memory_barrier.newLayout     = .PRESENT_SRC_KHR;
    //image_memory_barrier.srcQueueFamilyIndex = queue_family_index;
    //image_memory_barrier.dstQueueFamilyIndex = queue_family_index;
    //image_memory_barrier.image = swapchain_images[swapchain_image_index];
    //image_memory_barrier.subresourceRange = subresource_range;
    vkCmdPipelineBarrier(command_buffers[index], .TRANSFER_BIT, .BOTTOM_OF_PIPE_BIT,
        0, 0, null, 0, null, 1, *image_memory_barrier);

    VK_CHECK(vkEndCommandBuffer(command_buffers[index]));

    submit_info := VkSubmitInfo.{
        waitSemaphoreCount   = 1,
        pWaitSemaphores      = *image_available_semaphores[index],
        pWaitDstStageMask    = VkPipelineStageFlags.[.COLOR_ATTACHMENT_OUTPUT_BIT].data,
        commandBufferCount   = 1,
        pCommandBuffers      = *command_buffers[index],
        signalSemaphoreCount = 1,
        pSignalSemaphores    = *render_finished_semaphores[index],
    };
    VK_CHECK(vkQueueSubmit(queue, 1, *submit_info, frame_fences[index]));

    // Present.
    present_info := VkPresentInfoKHR.{
        waitSemaphoreCount = 1,
        pWaitSemaphores    = *render_finished_semaphores[index],
        swapchainCount     = 1,
        pSwapchains        = *swapchain,
        pImageIndices      = *swapchain_image_index,
    };
    VK_CHECK(vkQueuePresentKHR(queue, *present_info));

    return true;
}