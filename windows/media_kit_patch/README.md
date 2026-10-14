# media_kit_video Windows multi-window routing fix

`media_kit_video_plugin.cc` is derived from media_kit_video 2.0.1, distributed under the included MIT license. The rest of the plugin still builds from the locked upstream package. The build substitutes only this translation unit; it does not modify the global Pub cache.

Upstream uses a process-wide `instance_` in its subclassed WindowProc. Registering a second Flutter engine replaces that pointer, so messages posted to the main window drain the child's task queue and call the child's original WindowProc. Subsequent main-window texture creation then waits forever.

This patch stores each plugin by its root HWND, looks it up using the message's HWND, and removes its entry when destroyed. Window registration and WindowProc dispatch run on the Windows UI thread. Upgrading the dependency requires reviewing this patch; the CMake version guard prevents silently applying it to another version.

The Windows integration test creates a child window, then opens a new main-window video texture, changes live strategy and reconnects before creating another child.

Source: https://github.com/media-kit/media-kit/tree/main/media_kit_video/windows
