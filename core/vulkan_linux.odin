// Vulkan loader library on Linux.
package core

// Android ships the loader unversioned only.
VK_LOADER :: "libvulkan.so" when ODIN_PLATFORM_SUBTARGET == .Android else "libvulkan.so.1"

// The loader name is the one the system resolves (VK_LOADER above); nothing
// to choose. Present so vk_instance can call it on every OS.
vk_loader_pick :: proc() {}
