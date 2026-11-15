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

#import "Window_Creation";
#import "Input";
#if OS ==.WINDOWS {
    #import "Windows";
}

DEBUG :: true;

debug_callback_handle: VkDebugReportCallbackEXT;

width: u32 = 640;
height: u32 = 480;

physical_device: VkPhysicalDevice;
queue_family_index:    u32;
queue:                 VkQueue;

MAX_PRESENT_MODE_COUNT :: 6; // At the moment in spec
MAX_SWAPCHAIN_IMAGES   :: 3;
swapchain: VkSwapchainKHR;
swapchain_image_count: u32;
swapchain_images: [MAX_SWAPCHAIN_IMAGES] VkImage;
swapchain_extent: VkExtent2D;
surface_format: VkSurfaceFormatKHR;

FRAME_COUNT :: 2;
frame_index := 0;
command_pool: VkCommandPool;
command_buffers: [FRAME_COUNT] VkCommandBuffer;
frame_fences: [FRAME_COUNT] VkFence; // Create with VK_FENCE_CREATE_SIGNALED_BIT.
image_available_semaphores: [FRAME_COUNT] VkSemaphore;
render_finished_semaphores: [FRAME_COUNT] VkSemaphore;

#import "String";
#import "System";
Simpler :: #import "Simpler";

main :: () {
    executable_path := path_strip_filename(get_path_of_running_executable());
    set_working_directory(executable_path);

    Simpler.init_logger(Simpler.simpler_logger);
    defer Simpler.deinit_logger();

    window := create_window(xx width, xx height, "3d");

    context.log_source = "Vulkan";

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

    if !create_swapchain(surface, device) {
        log("Swapchain initialization failed.");
        return;
    }
    defer destroy_swapchain(device, swapchain);

    init_render(device);
    defer deinit_render(device);

    context.log_source = "";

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

        draw_frame(device);

        reset_temporary_storage();
    }
}

error_callback :: (error: s32, description: *u8) #c_call {
    push_context {
        Simpler.remap_simpler_logger("Vulkan Error");
        log_error("Vulkan error %: %", error, to_string(description));
    }
}

debug_callback :: (flags: VkDebugReportFlagsEXT, objType: VkDebugReportObjectTypeEXT, obj: u64, location: u64, code: s32, layerPrefix: *u8, msg: *u8, userData: *void) -> VkBool32 #c_call {
    push_context {
        Simpler.remap_simpler_logger("Vulkan Debug");
        // TODO: Log more params
        log("%", to_string(msg));
    }
    return VK_FALSE;
}

log_available_vulkan_extensions :: () {
    log("Enumerating instance extensions.");

    extension_count: u32;
    extensions: [] VkExtensionProperties;

    result := vkEnumerateInstanceExtensionProperties(null, *extension_count, null);
    if result == .SUCCESS {
        extensions := NewArray(extension_count, VkExtensionProperties, initialized=false,, temp);
        result = vkEnumerateInstanceExtensionProperties(null, *extension_count, extensions.data);
    }

    if result == .INCOMPLETE {
        Simpler.log_warn("Enumerating instance extensions returned INCOMPLETE on second query. Continuing anyway.");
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

    instance_layer_count: u32;
    instance_layers: [] VkLayerProperties;

    result := vkEnumerateInstanceLayerProperties(*instance_layer_count, null);
    if result == .SUCCESS {
        instance_layers = NewArray(instance_layer_count, VkLayerProperties, initialized=false,, temp);
        result = vkEnumerateInstanceLayerProperties(*instance_layer_count, instance_layers.data);
    }

    if result == .INCOMPLETE {
        Simpler.log_warn("Enumerating instance layers returned INCOMPLETE on second query. Continuing anyway.");
    } else if result != .SUCCESS {
        log_error("Failed to enumerate instance layers: %.", result);
        return;
    }

    log("Found % instance layers:", instance_layers.count);
    for instance_layers {
        log("    (spec v.%, impl v.%) % \"%\"", it.specVersion, it.implementationVersion, to_string(it.layerName), to_string(it.description));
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
            vkCreateDebugReportCallbackEXT: PFN_vkCreateDebugReportCallbackEXT = xx vkGetInstanceProcAddr(instance, "vkCreateDebugReportCallbackEXT");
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
        } else {
            log_error("Vulkan debug layer initialization failed: %. Trying non-debug mode.", result);
            result = vkCreateInstance(*create_info, null, *instance);
        }
    }

    if result != .SUCCESS {
        log_error("Instance creation failed: %", result);
        return null;
    }
    return instance;
}

destroy_instance :: (instance: VkInstance) {
    #if DEBUG {
        if debug_callback_handle {
            vkDestroyDebugReportCallbackEXT: PFN_vkDestroyDebugReportCallbackEXT = xx vkGetInstanceProcAddr(instance, "vkDestroyDebugReportCallbackEXT");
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

    physical_device_count: u32;
    physical_devices: [] VkPhysicalDevice;

    result := vkEnumeratePhysicalDevices(instance, *physical_device_count, null);
    if result == .SUCCESS {
        physical_devices = NewArray(physical_device_count, VkPhysicalDevice, initialized=false,, temp);
        result := vkEnumeratePhysicalDevices(instance, *physical_device_count, physical_devices.data);
    }

    if result == .INCOMPLETE {
        Simpler.log_warn("Enumerating physical devices returned INCOMPLETE on second query. Continuing anyway.");
    } else if result != .SUCCESS {
        log_error("Failed to enumerate physical devices: %.", result);
        return null;
    }

    log("Found % physical device(s).", physical_devices.count);

    // Find a queue family that can present on this device/surface
    for it_physical_device: physical_devices {
        queue_family_count: u32;
        queue_families: [] VkQueueFamilyProperties;

        vkGetPhysicalDeviceQueueFamilyProperties(it_physical_device, *queue_family_count, null);
        queue_families = NewArray(queue_family_count, VkQueueFamilyProperties, initialized=false,, temp);
        vkGetPhysicalDeviceQueueFamilyProperties(it_physical_device, *queue_family_count, queue_families.data);

        log("Physical device #% supports % queues families.", it_index, queue_family_count);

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

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// vvvv CONTINUE HERE vvvv
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

create_swapchain :: (surface: VkSurfaceKHR, device: VkDevice) -> bool {
    // Use first available format
    format_count: u32 = 1;
    vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, *format_count, null); // suppress validation layer
    vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, *format_count, *surface_format);
    surface_format.format = ifx surface_format.format == .UNDEFINED then .B8G8R8A8_UNORM else surface_format.format;

    present_mode_count: u32 = 0;
    vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, *present_mode_count, null);
    present_modes: [MAX_PRESENT_MODE_COUNT] VkPresentModeKHR;
    present_mode_count = min(present_mode_count, MAX_PRESENT_MODE_COUNT);
    vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, *present_mode_count, present_modes.data);

    present_mode: VkPresentModeKHR = .FIFO_KHR;   // always supported.
    for 0..present_mode_count-1 {
        if present_modes[it] == .MAILBOX_KHR {
            present_mode = .MAILBOX_KHR;
            break;
        }
    }

    PRESENT_MODE_MAILBOX_IMAGE_COUNT: u32 : 3;
    PRESENT_MODE_DEFAULT_IMAGE_COUNT: u32 : 2;
    swapchain_image_count = ifx present_mode == .MAILBOX_KHR then PRESENT_MODE_MAILBOX_IMAGE_COUNT else PRESENT_MODE_DEFAULT_IMAGE_COUNT;

    surface_capabilities: VkSurfaceCapabilitiesKHR;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface, *surface_capabilities);

    swapchain_extent = surface_capabilities.currentExtent;
    if swapchain_extent.width == U32_MAX {
        // TODO: Why does this need width/height? When would it be U32_MAX?
        swapchain_extent.width  = clamp(width, surface_capabilities.minImageExtent.width, surface_capabilities.maxImageExtent.width);
        swapchain_extent.height = clamp(height, surface_capabilities.minImageExtent.height, surface_capabilities.maxImageExtent.height);
    }

    swapchain_create_info := VkSwapchainCreateInfoKHR.{
        surface          = surface,
        minImageCount    = swapchain_image_count,
        imageFormat      = surface_format.format,
        imageColorSpace  = surface_format.colorSpace,
        imageExtent      = swapchain_extent,
        imageArrayLayers = 1, // 2 for stere,
        imageUsage       = .COLOR_ATTACHMENT_BIT | .TRANSFER_DST_BIT,
        imageSharingMode = .EXCLUSIVE,
        preTransform     = surface_capabilities.currentTransform,
        compositeAlpha   = .OPAQUE_BIT_KHR,
        presentMode      = present_mode,
        clipped          = VK_TRUE,
    };

    result := vkCreateSwapchainKHR(device, *swapchain_create_info, null, *swapchain);
    if result != .SUCCESS {
        return false;
    }

    vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, null);
    vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, swapchain_images.data);

    return true;
}

destroy_swapchain :: (device: VkDevice, swapchain: VkSwapchainKHR) {
    vkDestroySwapchainKHR(device, swapchain, null);
}

init_render :: (device: VkDevice) {
    log("init_render");

    command_pool_create_info := VkCommandPoolCreateInfo.{
        flags            = .RESET_COMMAND_BUFFER_BIT,
        queueFamilyIndex = queue_family_index,
    };
    vkCreateCommandPool(device, *command_pool_create_info, null, *command_pool);

    command_buffer_allocate_info := VkCommandBufferAllocateInfo.{
        commandPool        = command_pool,
        level              = .PRIMARY,
        commandBufferCount = FRAME_COUNT,
    };
    vkAllocateCommandBuffers(device, *command_buffer_allocate_info, command_buffers.data);

    semaphore_create_info: VkSemaphoreCreateInfo;
    vkCreateSemaphore(device, *semaphore_create_info, null, *image_available_semaphores[0]);
    vkCreateSemaphore(device, *semaphore_create_info, null, *image_available_semaphores[1]);
    vkCreateSemaphore(device, *semaphore_create_info, null, *render_finished_semaphores[0]);
    vkCreateSemaphore(device, *semaphore_create_info, null, *render_finished_semaphores[1]);

    fence_create_info := VkFenceCreateInfo.{
        flags = .SIGNALED_BIT,
    };
    vkCreateFence(device, *fence_create_info, null, *frame_fences[0]);
    vkCreateFence(device, *fence_create_info, null, *frame_fences[1]);
}

deinit_render :: (device: VkDevice) {
    log("deinit_render");

    vkDeviceWaitIdle(device);
    vkDestroyFence(device, frame_fences[0], null);
    vkDestroyFence(device, frame_fences[1], null);
    vkDestroySemaphore(device, render_finished_semaphores[0], null);
    vkDestroySemaphore(device, render_finished_semaphores[1], null);
    vkDestroySemaphore(device, image_available_semaphores[0], null);
    vkDestroySemaphore(device, image_available_semaphores[1], null);
    vkDestroyCommandPool(device, command_pool, null);
}

draw_frame :: (device: VkDevice) {
    //log("Frame %", frame_index);

    u64_low, u64_high := get_integer_range(u64);

    frame_index += 1;
    index := frame_index % FRAME_COUNT;
    vkWaitForFences(device, 1, *frame_fences[index], VK_TRUE, u64_high);
    vkResetFences(device, 1, *frame_fences[index]);

    swapchain_image_index: u32;
    vkAcquireNextImageKHR(device, swapchain, u64_high, image_available_semaphores[index], VK_NULL_HANDLE, *swapchain_image_index);

    begin_info := VkCommandBufferBeginInfo.{
        flags = .ONE_TIME_SUBMIT_BIT
    };
    vkBeginCommandBuffer(command_buffers[index], *begin_info);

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

    vkCmdPipelineBarrier(command_buffers[index], .TRANSFER_BIT, .TRANSFER_BIT,
                         0, 0, null, 0, null, 1, *image_memory_barrier);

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

    vkCmdClearColorImage(command_buffers[index], swapchain_images[swapchain_image_index], .TRANSFER_DST_OPTIMAL, *clear_color, 1, *subresource_range);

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

    vkEndCommandBuffer(command_buffers[index]);

    submit_info := VkSubmitInfo.{
        waitSemaphoreCount   = 1,
        pWaitSemaphores      = *image_available_semaphores[index],
        pWaitDstStageMask    = VkPipelineStageFlags.[.COLOR_ATTACHMENT_OUTPUT_BIT].data,
        commandBufferCount   = 1,
        pCommandBuffers      = *command_buffers[index],
        signalSemaphoreCount = 1,
        pSignalSemaphores    = *render_finished_semaphores[index],
    };
    vkQueueSubmit(queue, 1, *submit_info, frame_fences[index]);

    // Present.
    present_info := VkPresentInfoKHR.{
        waitSemaphoreCount = 1,
        pWaitSemaphores    = *render_finished_semaphores[index],
        swapchainCount     = 1,
        pSwapchains        = *swapchain,
        pImageIndices      = *swapchain_image_index,
    };
    vkQueuePresentKHR(queue, *present_info);
}