# webview_all_windows shutdown crash fix

`webview_bridge.cc` is derived from webview_all_windows 1.5.2 (license included). Only this translation unit is replaced at build time; the Pub cache is not modified.

When a window whose Flutter engine hosted a webview closes, `FlutterWindowsEngine` destroys plugin registrars after it has already cleared the messenger's engine pointer. Upstream `~WebviewBridge` still calls `SetMethodCallHandler(nullptr)`, which crashes inside `FlutterDesktopMessengerSetCallback` (access violation at `flutter_windows.dll+0x15c1a` for engine d3d45dcf). Upstream already avoids this in `~WindowsHostApi`; the patch applies the same rule to the bridge: during shutdown (`DisableAsyncReplies()` was called) the handler is not unregistered. A webview disposed while the engine is alive still unregisters normally.

Upgrading the dependency requires reviewing this patch; the CMake version guard prevents silently applying it to another version.
