//! The run loop the core thread waits in (ROADMAP.md section 4.1): file
//! descriptors, one-shot timers, wakes from other threads, and signals. The
//! backend for the target OS is picked at compile time.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

const platform = switch (builtin.os.tag) {
    .macos => @import("../platform/macos/loop.zig"),
    else => @compileError("no run loop for " ++ @tagName(builtin.os.tag) ++ " until v0.8 (ROADMAP.md section 12)"),
};

/// Registrations at once (R3.8). The loop's own pipe takes one fd slot.
pub const fd_max_count = 32;
pub const timer_max_count = 32;

pub const Events = packed struct(u2) {
    readable: bool = false,
    writable: bool = false,
};

/// `events` holds the requested events that are ready.
pub const FdCallback = *const fn (ctx: *anyopaque, events: Events) void;
pub const TimerCallback = *const fn (ctx: *anyopaque) void;

/// The signals the loop catches: SIGINT and SIGTERM. The daemon adds the rest
/// in v0.2.
pub const Signal = enum { interrupt, terminate };

/// Wakes and signals that arrive before their callback runs count once.
pub const Handlers = struct {
    ctx: *anyopaque,
    on_wake: *const fn (ctx: *anyopaque) void,
    on_signal: *const fn (ctx: *anyopaque, signal: Signal) void,
};

pub const FdHandle = platform.FdHandle;
pub const TimerHandle = platform.TimerHandle;

/// Callbacks run one at a time on the thread that called `init`, which calls
/// every method but `wake`. For the daemon that is the main thread.
pub const Loop = struct {
    backend: platform.Loop,

    /// Installs the SIGINT and SIGTERM handlers, so only one Loop can exist at a
    /// time. `self` must stay in place until `deinit`.
    pub fn init(self: *Loop, handlers: Handlers) !void {
        return self.backend.init(handlers);
    }

    /// Restores the previous signal handlers and releases every registration.
    /// No thread may call `wake` from here on.
    pub fn deinit(self: *Loop) void {
        self.backend.deinit();
    }

    /// The caller keeps `fd` open until `removeFd`, and registers it only once.
    pub fn addFd(self: *Loop, fd: posix.fd_t, events: Events, ctx: *anyopaque, callback: FdCallback) !FdHandle {
        return self.backend.addFd(fd, events, ctx, callback);
    }

    /// The callback doesn't run again, even if the fd was ready in this pass.
    /// A stale handle is ignored.
    pub fn removeFd(self: *Loop, handle: FdHandle) void {
        self.backend.removeFd(handle);
    }

    /// One-shot only. There are no repeating timers in the daemon (R2.1).
    /// Timers fire in deadline order, and a handle is stale once its callback
    /// starts.
    pub fn addTimer(self: *Loop, after_ms: u32, ctx: *anyopaque, callback: TimerCallback) !TimerHandle {
        return self.backend.addTimer(after_ms, ctx, callback);
    }

    /// A stale handle, such as one whose timer fired, is ignored.
    pub fn cancelTimer(self: *Loop, handle: TimerHandle) void {
        self.backend.cancelTimer(handle);
    }

    /// Thread-safe and async-signal-safe: `on_wake` runs on the loop's thread
    /// soon after. It never blocks, locks or allocates (R2.3).
    pub fn wake(self: *Loop) void {
        self.backend.wake();
    }

    /// Runs callbacks until one of them calls `stop`.
    pub fn run(self: *Loop) !void {
        self.backend.run();
    }

    /// `run` returns once the current callback does.
    pub fn stop(self: *Loop) void {
        self.backend.stop();
    }
};

test {
    // The backend's tests. Linux has no backend until v0.8.
    if (builtin.os.tag == .macos) _ = platform;
}
