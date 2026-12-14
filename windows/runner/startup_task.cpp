#include "startup_task.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Foundation.h>

#include <memory>
#include <string>

namespace {

using flutter::EncodableValue;
using flutter::MethodResult;
using winrt::Windows::ApplicationModel::StartupTask;
using winrt::Windows::ApplicationModel::StartupTaskState;

// Same id as startup_task.task_id in pubspec.yaml (msix_config).
constexpr wchar_t kTaskId[] = L"lolremote";

std::string StateName(StartupTaskState state) {
  switch (state) {
    case StartupTaskState::Enabled:
      return "enabled";
    case StartupTaskState::DisabledByUser:  // switched off in Task Manager: only the user can turn it on there
      return "disabledByUser";
    case StartupTaskState::DisabledByPolicy:
      return "disabledByPolicy";
    case StartupTaskState::EnabledByPolicy:
      return "enabledByPolicy";
    default:
      return "disabled";
  }
}

// Runs on the UI thread (STA); co_await resumes there, so the result is sent from the right thread.
winrt::fire_and_forget Handle(bool change, bool enable,
                              std::unique_ptr<MethodResult<EncodableValue>> result) {
  std::string state = "unsupported";
  try {
    StartupTask task = co_await StartupTask::GetAsync(kTaskId);
    if (change && enable) {
      co_await task.RequestEnableAsync();
    } else if (change) {
      task.Disable();
    }
    state = StateName(task.State());
  } catch (...) {
    // No package identity (plain exe) or no startup task in the manifest.
  }
  result->Success(EncodableValue(state));
}

}  // namespace

void RegisterStartupTaskChannel(flutter::BinaryMessenger* messenger) {
  // Lives as long as the app: the channel must stay registered.
  static auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "lolremote/startup", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "get") {
      Handle(false, false, std::move(result));
    } else if (call.method_name() == "set") {
      const auto* on = std::get_if<bool>(call.arguments());
      Handle(true, on != nullptr && *on, std::move(result));
    } else {
      result->NotImplemented();
    }
  });
}
