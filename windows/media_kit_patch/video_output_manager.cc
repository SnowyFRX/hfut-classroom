// This file is a part of media_kit (https://github.com/media-kit/media-kit).
// Copyright (c) 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// MIT license; see LICENSE. Modified to acknowledge disposal after the native
// texture/render task queue is drained, before a child engine is destroyed.
#include "video_output_manager.h"
#include "video_output_lifecycle.h"

namespace media_kit_video {
namespace {
std::mutex disposal_mutex;
std::unordered_map<int64_t, std::function<void()>> disposal_callbacks;
}
void RegisterVideoOutputDisposal(int64_t handle, std::function<void()> callback) {
  std::lock_guard<std::mutex> lock(disposal_mutex);
  disposal_callbacks[handle] = std::move(callback);
}
void CompleteVideoOutputDisposal(int64_t handle) {
  std::function<void()> callback;
  {
    std::lock_guard<std::mutex> lock(disposal_mutex);
    auto it = disposal_callbacks.find(handle);
    if (it != disposal_callbacks.end()) {
      callback = std::move(it->second);
      disposal_callbacks.erase(it);
    }
  }
  if (callback) callback();
}
}

VideoOutputManager::VideoOutputManager(flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {}

void VideoOutputManager::Create(int64_t handle,
    VideoOutputConfiguration configuration,
    std::function<void(int64_t, int64_t, int64_t)> texture_update_callback) {
  std::thread([=]() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (video_outputs_.find(handle) == video_outputs_.end()) {
      auto instance = std::make_unique<VideoOutput>(handle, configuration,
          registrar_, thread_pool_.get());
      instance->SetTextureUpdateCallback(texture_update_callback);
      video_outputs_.insert(std::make_pair(handle, std::move(instance)));
    }
  }).detach();
}

void VideoOutputManager::SetSize(int64_t handle, std::optional<int64_t> width,
    std::optional<int64_t> height) {
  std::thread([=]() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (video_outputs_.find(handle) != video_outputs_.end()) {
      video_outputs_[handle]->SetSize(width, height);
    }
  }).detach();
}

void VideoOutputManager::Dispose(int64_t handle) {
  std::thread([=]() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (video_outputs_.find(handle) != video_outputs_.end()) {
      // The destructor waits for Flutter texture unregistration, then enqueues
      // render-context cleanup. The following task runs after both finish.
      video_outputs_.erase(handle);
    }
    thread_pool_->Post([handle]() {
      media_kit_video::CompleteVideoOutputDisposal(handle);
    });
  }).detach();
}

VideoOutputManager::~VideoOutputManager() {
  std::lock_guard<std::mutex> lock(mutex_);
  video_outputs_.clear();
}
