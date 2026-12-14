#ifndef RUNNER_STARTUP_TASK_H_
#define RUNNER_STARTUP_TASK_H_

#include <flutter/binary_messenger.h>

// Channel "lolremote/startup": the app's Windows startup task (MSIX only).
//   get           -> state
//   set(bool on)  -> state after the change
// state: "enabled", "disabled", "disabledByUser", "disabledByPolicy",
//        "enabledByPolicy" or "unsupported" (not installed as a package, e.g. debug builds).
void RegisterStartupTaskChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_STARTUP_TASK_H_
