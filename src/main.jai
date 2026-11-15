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
swapchainImageCount: u32;
swapchainImages: [MAX_SWAPCHAIN_IMAGES] VkImage;
swapchainExtent: VkExtent2D;
surfaceFormat: VkSurfaceFormatKHR;

FRAME_COUNT :: 2;
frame_index := 0;
commandPool: VkCommandPool;
commandBuffers: [FRAME_COUNT] VkCommandBuffer;
frameFences: [FRAME_COUNT] VkFence; // Create with VK_FENCE_CREATE_SIGNALED_BIT.
imageAvailableSemaphores: [FRAME_COUNT] VkSemaphore;
renderFinishedSemaphores: [FRAME_COUNT] VkSemaphore;

Simpler :: #import "Simpler";

main :: () {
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

    if !init_swapchain(surface, device) {
        log("Swapchain initialization failed.");
        return;
    }
    defer deinit_swapchain(device, swapchain);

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
        log_error("Vulkan error %: %", error, to_string(description));
    }
}

debug_callback :: (flags: VkDebugReportFlagsEXT, objType: VkDebugReportObjectTypeEXT, obj: u64, location: u64, code: s32, layerPrefix: *u8, msg: *u8, userData: *void) -> VkBool32 #c_call {
    push_context {
        // TODO: Log more params
        log("Vulkan debug report: %", to_string(msg));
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

init_swapchain :: (surface: VkSurfaceKHR, device: VkDevice) -> bool {
    PRESENT_MODE_MAILBOX_IMAGE_COUNT :u32: 3;
    PRESENT_MODE_DEFAULT_IMAGE_COUNT :u32: 2;

    // Use first available format
    formatCount : u32 = 1;
    vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, *formatCount, null); // suppress validation layer
    vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, *formatCount, *surfaceFormat);
    surfaceFormat.format = ifx surfaceFormat.format == .UNDEFINED then .B8G8R8A8_UNORM else surfaceFormat.format;

    presentModeCount : u32 = 0;
    vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, *presentModeCount, null);
    presentModes: [MAX_PRESENT_MODE_COUNT]VkPresentModeKHR;
    presentModeCount = min(presentModeCount, MAX_PRESENT_MODE_COUNT);
    vkGetPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, *presentModeCount, presentModes.data);

    presentMode : VkPresentModeKHR = .FIFO_KHR;   // always supported.
    for 0..presentModeCount-1 {
        if presentModes[it] == .MAILBOX_KHR {
            presentMode = .MAILBOX_KHR;
            break;
        }
    }

    swapchainImageCount = ifx presentMode == .MAILBOX_KHR  then PRESENT_MODE_MAILBOX_IMAGE_COUNT else  PRESENT_MODE_DEFAULT_IMAGE_COUNT;

    surfaceCapabilities: VkSurfaceCapabilitiesKHR;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface, *surfaceCapabilities);

    swapchainExtent = surfaceCapabilities.currentExtent;
    if swapchainExtent.width == U32_MAX {
        // TODO: Why does this need width/height? When would it be U32_MAX?
        swapchainExtent.width  = clamp(width, surfaceCapabilities.minImageExtent.width, surfaceCapabilities.maxImageExtent.width);
        swapchainExtent.height = clamp(height, surfaceCapabilities.minImageExtent.height, surfaceCapabilities.maxImageExtent.height);
    }

    swapChainCreateInfo: VkSwapchainCreateInfoKHR;
    {
        swapChainCreateInfo.surface = surface;

        using,except(surface) swapChainCreateInfo;
        minImageCount               = swapchainImageCount;
        imageFormat                 = surfaceFormat.format;
        imageColorSpace             = surfaceFormat.colorSpace;
        imageExtent                 = swapchainExtent;
        imageArrayLayers            = 1; // 2 for stereo
        imageUsage                  |= .COLOR_ATTACHMENT_BIT;
        imageUsage                  |=  .TRANSFER_DST_BIT;
        imageSharingMode            = .EXCLUSIVE;
        preTransform                = surfaceCapabilities.currentTransform;
        compositeAlpha              = .OPAQUE_BIT_KHR;
        presentMode                 = presentMode;
        clipped                     = VK_TRUE;
    }

    result := vkCreateSwapchainKHR(device, *swapChainCreateInfo, null, *swapchain);
    if result != .SUCCESS {
        return false;
    }

    vkGetSwapchainImagesKHR(device, swapchain, *swapchainImageCount, null);
    vkGetSwapchainImagesKHR(device, swapchain, *swapchainImageCount, swapchainImages.data);

    return true;
}

deinit_swapchain :: (device: VkDevice, swapchain: VkSwapchainKHR) {
    vkDestroySwapchainKHR(device, swapchain, null);
}

init_render :: (device: VkDevice) {
    log("init_render");

    commandPoolCreateInfo: VkCommandPoolCreateInfo;
    commandPoolCreateInfo.flags            = .RESET_COMMAND_BUFFER_BIT;
    commandPoolCreateInfo.queueFamilyIndex = queue_family_index;
    vkCreateCommandPool(device, *commandPoolCreateInfo, null, *commandPool);

    commandBufferAllocInfo: VkCommandBufferAllocateInfo;
    commandBufferAllocInfo.commandPool        = commandPool;
    commandBufferAllocInfo.level              = .PRIMARY;
    commandBufferAllocInfo.commandBufferCount = FRAME_COUNT;

    vkAllocateCommandBuffers(device, *commandBufferAllocInfo, commandBuffers.data);

    semaphoreCreateInfo: VkSemaphoreCreateInfo;
    vkCreateSemaphore(device, *semaphoreCreateInfo, null, *imageAvailableSemaphores[0]);
    vkCreateSemaphore(device, *semaphoreCreateInfo, null, *imageAvailableSemaphores[1]);
    vkCreateSemaphore(device, *semaphoreCreateInfo, null, *renderFinishedSemaphores[0]);
    vkCreateSemaphore(device, *semaphoreCreateInfo, null, *renderFinishedSemaphores[1]);

    fenceCreateInfo: VkFenceCreateInfo;
    fenceCreateInfo.flags = .SIGNALED_BIT;

    vkCreateFence(device, *fenceCreateInfo, null, *frameFences[0]);
    vkCreateFence(device, *fenceCreateInfo, null, *frameFences[1]);
}

deinit_render :: (device: VkDevice) {
    log("deinit_render");

    vkDeviceWaitIdle(device);
    vkDestroyFence(device, frameFences[0], null);
    vkDestroyFence(device, frameFences[1], null);
    vkDestroySemaphore(device, renderFinishedSemaphores[0], null);
    vkDestroySemaphore(device, renderFinishedSemaphores[1], null);
    vkDestroySemaphore(device, imageAvailableSemaphores[0], null);
    vkDestroySemaphore(device, imageAvailableSemaphores[1], null);
    vkDestroyCommandPool(device, commandPool, null);
}

draw_frame :: (device: VkDevice) {
    //log("Frame %", frame_index);

    u64_low, u64_high := get_integer_range(u64);

    frame_index += 1;
    index := frame_index % FRAME_COUNT;
    vkWaitForFences(device, 1, *frameFences[index], VK_TRUE, u64_high);
    vkResetFences(device, 1, *frameFences[index]);

    imageIndex: u32;
    vkAcquireNextImageKHR(device, swapchain, u64_high, imageAvailableSemaphores[index], VK_NULL_HANDLE, *imageIndex);

    beginInfo: VkCommandBufferBeginInfo;
    beginInfo.flags = .ONE_TIME_SUBMIT_BIT;

    vkBeginCommandBuffer(commandBuffers[index], *beginInfo);

    // @@ ...


    // Clear frame.
    subResourceRange := VkImageSubresourceRange.{
        aspectMask     = .COLOR_BIT,
        baseMipLevel   = 0,
        levelCount     = VK_REMAINING_MIP_LEVELS,
        baseArrayLayer = 0,
        layerCount     = VK_REMAINING_ARRAY_LAYERS,
    };

    // Change layout of image to be optimal for clearing
    imgMemoryBarrier := VkImageMemoryBarrier.{
        srcAccessMask       = 0,
        dstAccessMask       = .TRANSFER_WRITE_BIT,
        oldLayout           = .UNDEFINED,
        newLayout           = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = queue_family_index,
        dstQueueFamilyIndex = queue_family_index,
        image               = swapchainImages[imageIndex],
        subresourceRange    = subResourceRange,
    };

    vkCmdPipelineBarrier(commandBuffers[index], .TRANSFER_BIT, .TRANSFER_BIT,
                         0, 0, null, 0, null, 1, *imgMemoryBarrier);

    clearColor: VkClearColorValue;
    {
        // Pick a color with which to clear the screen.
        color1 := Vector4.{1,  1, 0, 1};
        color2 := Vector4.{.15, 0, 1, 1};

        now := seconds_since_init();
        t := cos(cast(float) now) * .3 + .7;
        Clamp(*t, 0, 1);
        color := lerp(color1, color2, t);
        clearColor._float32 = color.component;
        // clearColor._float32 = float.[1, 1, 0, 1];
    }

    vkCmdClearColorImage(commandBuffers[index], swapchainImages[imageIndex], .TRANSFER_DST_OPTIMAL, *clearColor, 1, *subResourceRange);

    // Change layout of image to be optimal for presenting
    imgMemoryBarrier.srcAccessMask = .TRANSFER_WRITE_BIT;
    imgMemoryBarrier.dstAccessMask = .MEMORY_READ_BIT;
    imgMemoryBarrier.oldLayout     = .TRANSFER_DST_OPTIMAL;
    imgMemoryBarrier.newLayout     = .PRESENT_SRC_KHR;
    //imgMemoryBarrier.srcQueueFamilyIndex = queue_family_index;
    //imgMemoryBarrier.dstQueueFamilyIndex = queue_family_index;
    //imgMemoryBarrier.image = swapchainImages[imageIndex];
    //imgMemoryBarrier.subresourceRange = subResourceRange;
    vkCmdPipelineBarrier(commandBuffers[index], .TRANSFER_BIT, .BOTTOM_OF_PIPE_BIT,
        0, 0, null, 0, null, 1, *imgMemoryBarrier);

    vkEndCommandBuffer(commandBuffers[index]);

    submitInfo := VkSubmitInfo.{
        waitSemaphoreCount   = 1,
        pWaitSemaphores      = *imageAvailableSemaphores[index],
        pWaitDstStageMask    = VkPipelineStageFlags.[.COLOR_ATTACHMENT_OUTPUT_BIT].data,
        commandBufferCount   = 1,
        pCommandBuffers      = *commandBuffers[index],
        signalSemaphoreCount = 1,
        pSignalSemaphores    = *renderFinishedSemaphores[index],
    };
    vkQueueSubmit(queue, 1, *submitInfo, frameFences[index]);

    // Present.
    presentInfo := VkPresentInfoKHR.{
        waitSemaphoreCount = 1,
        pWaitSemaphores    = *renderFinishedSemaphores[index],
        swapchainCount     = 1,
        pSwapchains        = *swapchain,
        pImageIndices      = *imageIndex,
    };
    vkQueuePresentKHR(queue, *presentInfo);
}