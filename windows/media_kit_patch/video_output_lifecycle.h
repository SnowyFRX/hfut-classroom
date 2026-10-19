// Copyright (c) 2026. Distributed under the MIT license in this directory.
#ifndef HFUT_VIDEO_OUTPUT_LIFECYCLE_H_
#define HFUT_VIDEO_OUTPUT_LIFECYCLE_H_
#include <cstdint>
#include <functional>
namespace media_kit_video {
void RegisterVideoOutputDisposal(int64_t handle, std::function<void()> callback);
void CompleteVideoOutputDisposal(int64_t handle);
}  // namespace media_kit_video
#endif
