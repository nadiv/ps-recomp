// Vulkan loader library on macOS: the Vulkan loader, which finds MoltenVK
// through its ICD manifest and puts it in front of Metal.
//
// Not libMoltenVK.dylib itself: a bare library name has no search path on
// macOS, and the loader is what implements vkCreateInstance's ICD discovery,
// so pointing this at MoltenVK directly would skip it. The path is absolute
// for that reason; it is where Homebrew installs vulkan-loader on arm64.
package core

VK_LOADER :: "/opt/homebrew/lib/libvulkan.1.dylib"
