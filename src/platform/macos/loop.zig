//! The run loop on macOS (ROADMAP.md section 4.1): the thread's CFRunLoop, a
//! CFFileDescriptor for each fd and a one-shot CFRunLoopTimer for each timer.
//! `wake` and the signal handler write a byte to a self-pipe that the loop
//! reads like any other fd. `CFRunLoopSourceSignal` and `CFRunLoopWakeUp` lock
//! a pthread mutex, so a signal handler can't call them and the audio callback
//! must not (R2.3).

const std = @import("std");
const posix = std.posix;
const loop = @import("../../daemon/loop.zig");

// CFBase.h, CFDate.h, CFRunLoop.h and CFFileDescriptor.h.
const Boolean = u8;
const CFIndex = c_long;
const CFOptionFlags = c_ulong;
const CFTimeInterval = f64;
const CFAbsoluteTime = f64;
const CFAllocatorRef = ?*const opaque {};
const CFStringRef = *const opaque {};
const CFRunLoopRef = *opaque {};
const CFRunLoopSourceRef = *opaque {};
const CFRunLoopTimerRef = *opaque {};
const CFFileDescriptorRef = *opaque {};

/// `CFFileDescriptorContext` and `CFRunLoopTimerContext` share this layout.
const Context = extern struct {
    version: CFIndex = 0,
    info: *anyopaque,
    retain: ?*const fn (info: *anyopaque) callconv(.c) *anyopaque = null,
    release: ?*const fn (info: *anyopaque) callconv(.c) void = null,
    copy_description: ?*const fn (info: *anyopaque) callconv(.c) CFStringRef = null,
};

const FdCallout = *const fn (descriptor: CFFileDescriptorRef, fired: CFOptionFlags, info: *anyopaque) callconv(.c) void;
const TimerCallout = *const fn (timer: CFRunLoopTimerRef, info: *anyopaque) callconv(.c) void;

/// kCFFileDescriptorReadCallBack and kCFFileDescriptorWriteCallBack.
const read_callback: CFOptionFlags = 1 << 0;
const write_callback: CFOptionFlags = 1 << 1;

extern const kCFRunLoopCommonModes: CFStringRef;
extern fn CFRelease(cf: *const anyopaque) void;
extern fn CFAbsoluteTimeGetCurrent() CFAbsoluteTime;
extern fn CFRunLoopGetCurrent() CFRunLoopRef;
extern fn CFRunLoopRun() void;
extern fn CFRunLoopStop(run_loop: CFRunLoopRef) void;
extern fn CFRunLoopAddSource(run_loop: CFRunLoopRef, source: CFRunLoopSourceRef, mode: CFStringRef) void;
extern fn CFRunLoopAddTimer(run_loop: CFRunLoopRef, timer: CFRunLoopTimerRef, mode: CFStringRef) void;
extern fn CFRunLoopTimerCreate(allocator: CFAllocatorRef, fire_date: CFAbsoluteTime, interval: CFTimeInterval, flags: CFOptionFlags, order: CFIndex, callout: TimerCallout, context: *Context) ?CFRunLoopTimerRef;
extern fn CFRunLoopTimerInvalidate(timer: CFRunLoopTimerRef) void;
extern fn CFFileDescriptorCreate(allocator: CFAllocatorRef, fd: c_int, close_on_invalidate: Boolean, callout: FdCallout, context: *const Context) ?CFFileDescriptorRef;
extern fn CFFileDescriptorCreateRunLoopSource(allocator: CFAllocatorRef, descriptor: CFFileDescriptorRef, order: CFIndex) ?CFRunLoopSourceRef;
extern fn CFFileDescriptorEnableCallBacks(descriptor: CFFileDescriptorRef, types: CFOptionFlags) void;
extern fn CFFileDescriptorInvalidate(descriptor: CFFileDescriptorRef) void;

// For the tests.
const RunResult = enum(i32) { finished = 1, stopped = 2, timed_out = 3, handled_source = 4, _ };
extern const kCFRunLoopDefaultMode: CFStringRef;
extern fn CFRunLoopRunInMode(mode: CFStringRef, seconds: CFTimeInterval, return_after_source_handled: Boolean) RunResult;

pub const FdHandle = struct { index: u32, generation: u32 };
pub const TimerHandle = struct { index: u32, generation: u32 };

/// A slot's generation moves on each release, which makes old handles stale.
const FdSlot = struct {
    generation: u32 = 0,
    live: ?FdRegistration = null,
};

const FdRegistration = struct {
    descriptor: CFFileDescriptorRef,
    source: CFRunLoopSourceRef,
    types: CFOptionFlags,
    ctx: *anyopaque,
    callback: loop.FdCallback,
};

const TimerSlot = struct {
    generation: u32 = 0,
    live: ?TimerRegistration = null,
};

const TimerRegistration = struct {
    timer: CFRunLoopTimerRef,
    ctx: *anyopaque,
    callback: loop.TimerCallback,
};

const signal_numbers: std.enums.EnumArray(loop.Signal, posix.SIG) = .init(.{
    .interrupt = .INT,
    .terminate = .TERM,
});

const wake_bit: u32 = 1;

fn signalBit(signal: loop.Signal) u32 {
    return (wake_bit << 1) << @backingInt(signal);
}

/// The Loop whose pipe the signal handler writes to: a handler takes no context.
var active_loop: std.atomic.Value(?*Loop) = .init(null);
/// Signal handlers running on any thread. `deinit` waits for them to finish
/// before it closes the pipe they write to.
var handlers_running: std.atomic.Value(u32) = .init(0);

pub const Loop = struct {
    run_loop: CFRunLoopRef,
    handlers: loop.Handlers,
    /// Read end, then write end. Both nonblocking.
    pipe: [2]posix.fd_t,
    /// `wake_bit` and a `signalBit` for each signal that has arrived since the
    /// loop last read the pipe.
    pending: std.atomic.Value(u32),
    previous_actions: std.enums.EnumArray(loop.Signal, posix.Sigaction),
    fds: [loop.fd_max_count]FdSlot,
    timers: [loop.timer_max_count]TimerSlot,

    pub fn init(self: *Loop, handlers: loop.Handlers) !void {
        const pipe = try std.Io.Threaded.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer for (pipe) |fd| std.Io.Threaded.closeFd(fd);
        self.* = .{
            .run_loop = CFRunLoopGetCurrent(),
            .handlers = handlers,
            .pipe = pipe,
            .pending = .init(0),
            .previous_actions = undefined,
            .fds = @splat(.{}),
            .timers = @splat(.{}),
        };
        const pipe_handle = try self.addFd(pipe[0], .{ .readable = true }, self, readPipe);
        errdefer self.removeFd(pipe_handle);
        if (active_loop.cmpxchgStrong(null, self, .seq_cst, .seq_cst) != null) return error.LoopExists;
        const action: posix.Sigaction = .{
            .handler = .{ .handler = &handleSignal },
            .mask = posix.sigemptyset(),
            .flags = posix.SA.RESTART,
        };
        for (std.enums.values(loop.Signal)) |signal| {
            posix.sigaction(signal_numbers.get(signal), &action, self.previous_actions.getPtr(signal));
        }
    }

    pub fn deinit(self: *Loop) void {
        for (std.enums.values(loop.Signal)) |signal| {
            posix.sigaction(signal_numbers.get(signal), self.previous_actions.getPtrConst(signal), null);
        }
        active_loop.store(null, .seq_cst);
        while (handlers_running.load(.seq_cst) != 0) std.atomic.spinLoopHint();
        for (&self.fds) |*slot| releaseFd(slot);
        for (&self.timers) |*slot| releaseTimer(slot);
        // The write end first: a write to a pipe without a reader raises SIGPIPE.
        std.Io.Threaded.closeFd(self.pipe[1]);
        std.Io.Threaded.closeFd(self.pipe[0]);
        self.* = undefined;
    }

    pub fn addFd(self: *Loop, fd: posix.fd_t, events: loop.Events, ctx: *anyopaque, callback: loop.FdCallback) !FdHandle {
        const index = freeSlot(FdSlot, &self.fds) orelse return error.TooManyFds;
        const slot = &self.fds[index];
        const context: Context = .{ .info = slot };
        const descriptor = CFFileDescriptorCreate(null, fd, 0, &fdCallout, &context) orelse return error.SystemResources;
        errdefer {
            CFFileDescriptorInvalidate(descriptor);
            CFRelease(descriptor);
        }
        const source = CFFileDescriptorCreateRunLoopSource(null, descriptor, 0) orelse return error.SystemResources;
        // Common modes keep the fd served while a menu is open.
        CFRunLoopAddSource(self.run_loop, source, kCFRunLoopCommonModes);
        const types = (if (events.readable) read_callback else 0) | (if (events.writable) write_callback else 0);
        slot.live = .{ .descriptor = descriptor, .source = source, .types = types, .ctx = ctx, .callback = callback };
        CFFileDescriptorEnableCallBacks(descriptor, types);
        return .{ .index = index, .generation = slot.generation };
    }

    pub fn removeFd(self: *Loop, handle: FdHandle) void {
        const slot = &self.fds[handle.index];
        if (slot.generation == handle.generation) releaseFd(slot);
    }

    pub fn addTimer(self: *Loop, after_ms: u32, ctx: *anyopaque, callback: loop.TimerCallback) !TimerHandle {
        const index = freeSlot(TimerSlot, &self.timers) orelse return error.TooManyTimers;
        const slot = &self.timers[index];
        var context: Context = .{ .info = slot };
        const after_secs = @as(CFTimeInterval, @floatFromInt(after_ms)) / std.time.ms_per_s;
        // An interval of 0 makes the timer one-shot.
        const timer = CFRunLoopTimerCreate(null, CFAbsoluteTimeGetCurrent() + after_secs, 0, 0, 0, &timerCallout, &context) orelse
            return error.SystemResources;
        CFRunLoopAddTimer(self.run_loop, timer, kCFRunLoopCommonModes);
        slot.live = .{ .timer = timer, .ctx = ctx, .callback = callback };
        return .{ .index = index, .generation = slot.generation };
    }

    pub fn cancelTimer(self: *Loop, handle: TimerHandle) void {
        const slot = &self.timers[handle.index];
        if (slot.generation == handle.generation) releaseTimer(slot);
    }

    pub fn wake(self: *Loop) void {
        self.post(wake_bit);
    }

    pub fn run(_: *Loop) void {
        CFRunLoopRun();
    }

    pub fn stop(self: *Loop) void {
        CFRunLoopStop(self.run_loop);
    }

    /// Async-signal-safe. Writes a byte only when it sets `bit`, so a few
    /// bytes at most wait in the pipe and it never fills.
    fn post(self: *Loop, bit: u32) void {
        if (self.pending.fetchOr(bit, .acq_rel) & bit != 0) return;
        const byte = [1]u8{0};
        // Nothing but EINTR can fail on this pipe: it never fills, and the read
        // end stays open while anyone may call `post`.
        while (posix.errno(std.c.write(self.pipe[1], &byte, byte.len)) == .INTR) {}
    }
};

fn freeSlot(comptime Slot: type, slots: []const Slot) ?u32 {
    for (slots, 0..) |slot, index| {
        if (slot.live == null) return @intCast(index);
    }
    return null;
}

fn releaseFd(slot: *FdSlot) void {
    const live = slot.live orelse return;
    slot.live = null;
    slot.generation +%= 1;
    // Also takes the source off the run loop.
    CFFileDescriptorInvalidate(live.descriptor);
    CFRelease(live.source);
    CFRelease(live.descriptor);
}

fn releaseTimer(slot: *TimerSlot) void {
    const live = slot.live orelse return;
    slot.live = null;
    slot.generation +%= 1;
    CFRunLoopTimerInvalidate(live.timer);
    CFRelease(live.timer);
}

fn fdCallout(descriptor: CFFileDescriptorRef, fired: CFOptionFlags, info: *anyopaque) callconv(.c) void {
    const slot: *FdSlot = @ptrCast(@alignCast(info));
    const live = slot.live orelse return;
    // An earlier callback in this pass removed the fd and filled the slot again.
    if (live.descriptor != descriptor) return;
    const generation = slot.generation;
    live.callback(live.ctx, .{ .readable = fired & read_callback != 0, .writable = fired & write_callback != 0 });
    // Callbacks are one-shot until enabled again, unless the callback removed the fd.
    if (slot.generation == generation) CFFileDescriptorEnableCallBacks(descriptor, live.types);
}

fn timerCallout(timer: CFRunLoopTimerRef, info: *anyopaque) callconv(.c) void {
    const slot: *TimerSlot = @ptrCast(@alignCast(info));
    const live = slot.live orelse return;
    if (live.timer != timer) return;
    // CoreFoundation holds its own reference until the callout returns.
    releaseTimer(slot);
    live.callback(live.ctx);
}

fn readPipe(ctx: *anyopaque, _: loop.Events) void {
    const self: *Loop = @ptrCast(@alignCast(ctx));
    var bytes: [8]u8 = undefined;
    // Reading this pipe fails only with WouldBlock, once it is empty.
    while (posix.read(self.pipe[0], &bytes)) |count| {
        if (count < bytes.len) break;
    } else |_| {}
    const pending = self.pending.swap(0, .acquire);
    for (std.enums.values(loop.Signal)) |signal| {
        if (pending & signalBit(signal) != 0) self.handlers.on_signal(self.handlers.ctx, signal);
    }
    if (pending & wake_bit != 0) self.handlers.on_wake(self.handlers.ctx);
}

fn handleSignal(number: posix.SIG) callconv(.c) void {
    _ = handlers_running.fetchAdd(1, .seq_cst);
    defer _ = handlers_running.fetchSub(1, .seq_cst);
    const self = active_loop.load(.seq_cst) orelse return;
    const saved_errno = std.c._errno().*;
    defer std.c._errno().* = saved_errno;
    for (std.enums.values(loop.Signal)) |signal| {
        if (signal_numbers.get(signal) == number) self.post(signalBit(signal));
    }
}

const testing = std.testing;

/// Records what the loop's handlers see, and stops the loop once `done` holds.
const Probe = struct {
    loop: *loop.Loop,
    done: *const fn (probe: *Probe) bool,
    wakes: u32 = 0,
    wake_thread: ?std.Thread.Id = null,
    signals: std.EnumSet(loop.Signal) = .empty,
    /// Set by the thread in the test of `wake` from another thread.
    waker_finished: std.atomic.Value(bool) = .init(false),

    fn handlers(probe: *Probe) loop.Handlers {
        return .{ .ctx = probe, .on_wake = onWake, .on_signal = onSignal };
    }

    fn onWake(ctx: *anyopaque) void {
        const probe: *Probe = @ptrCast(@alignCast(ctx));
        probe.wakes += 1;
        probe.wake_thread = std.Thread.getCurrentId();
        if (probe.done(probe)) probe.loop.stop();
    }

    fn onSignal(ctx: *anyopaque, signal: loop.Signal) void {
        const probe: *Probe = @ptrCast(@alignCast(ctx));
        probe.signals.insert(signal);
        if (probe.done(probe)) probe.loop.stop();
    }

    fn never(_: *Probe) bool {
        return false;
    }
};

fn testPipe() ![2]posix.fd_t {
    return std.Io.Threaded.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
}

fn closePipe(pipe: [2]posix.fd_t) void {
    for (pipe) |fd| std.Io.Threaded.closeFd(fd);
}

fn writeByte(fd: posix.fd_t) error{WriteFailed}!void {
    const byte = [1]u8{0};
    if (std.c.write(fd, &byte, byte.len) != byte.len) return error.WriteFailed;
}

fn ignoreReady(_: *anyopaque, _: loop.Events) void {}
fn ignoreFire(_: *anyopaque) void {}

const test_deadline_ms = 10_000;
const never_ms = std.math.maxInt(u32);

/// Runs `event_loop` until a callback stops it, and fails instead of hanging
/// when none does within `test_deadline_ms`.
fn runUntilStopped(event_loop: *loop.Loop) !void {
    const Deadline = struct {
        loop: *loop.Loop,
        passed: bool = false,

        fn onFire(ctx: *anyopaque) void {
            const deadline: *@This() = @ptrCast(@alignCast(ctx));
            deadline.passed = true;
            deadline.loop.stop();
        }
    };
    var deadline: Deadline = .{ .loop = event_loop };
    const timer = try event_loop.addTimer(test_deadline_ms, &deadline, Deadline.onFire);
    defer event_loop.cancelTimer(timer);
    try event_loop.run();
    if (deadline.passed) return error.Timeout;
}

test "loop calls an fd back each time it becomes readable, until removed in its callback" {
    const Reader = struct {
        loop: *loop.Loop,
        pipe: [2]posix.fd_t,
        handle: loop.FdHandle = undefined,
        calls: u32 = 0,
        events: loop.Events = .{},

        fn onReady(ctx: *anyopaque, events: loop.Events) void {
            const reader: *@This() = @ptrCast(@alignCast(ctx));
            reader.calls += 1;
            reader.events = events;
            var bytes: [8]u8 = undefined;
            // On any failure the loop stops early and the call count shows it.
            _ = posix.read(reader.pipe[0], &bytes) catch return reader.loop.stop();
            if (reader.calls == 1) return writeByte(reader.pipe[1]) catch reader.loop.stop();
            reader.loop.removeFd(reader.handle);
            reader.loop.stop();
        }
    };
    const pipe = try testPipe();
    defer closePipe(pipe);
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var reader: Reader = .{ .loop = &event_loop, .pipe = pipe };
    reader.handle = try event_loop.addFd(pipe[0], .{ .readable = true }, &reader, Reader.onReady);
    try writeByte(pipe[1]);

    try runUntilStopped(&event_loop);

    try testing.expectEqual(2, reader.calls);
    try testing.expectEqual(loop.Events{ .readable = true }, reader.events);
}

test "loop reports a writable fd" {
    const Writer = struct {
        loop: *loop.Loop,
        handle: loop.FdHandle = undefined,
        events: loop.Events = .{},

        fn onReady(ctx: *anyopaque, events: loop.Events) void {
            const writer: *@This() = @ptrCast(@alignCast(ctx));
            writer.events = events;
            writer.loop.removeFd(writer.handle);
            writer.loop.stop();
        }
    };
    const pipe = try testPipe();
    defer closePipe(pipe);
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var writer: Writer = .{ .loop = &event_loop };
    writer.handle = try event_loop.addFd(pipe[1], .{ .writable = true }, &writer, Writer.onReady);

    try runUntilStopped(&event_loop);

    try testing.expectEqual(loop.Events{ .writable = true }, writer.events);
}

test "loop never calls back a removed fd, even one that was ready" {
    const Pair = struct {
        loop: *loop.Loop,
        handles: [2]loop.FdHandle = undefined,
        calls: u32 = 0,

        /// Whichever of the pair runs first removes both, so the other never runs.
        fn onReady(ctx: *anyopaque, _: loop.Events) void {
            const pair: *@This() = @ptrCast(@alignCast(ctx));
            pair.calls += 1;
            for (pair.handles) |handle| pair.loop.removeFd(handle);
            pair.loop.stop();
        }

        fn onRemoved(ctx: *anyopaque, _: loop.Events) void {
            const pair: *@This() = @ptrCast(@alignCast(ctx));
            pair.calls += 100;
        }
    };
    var pipes: [3][2]posix.fd_t = undefined;
    for (&pipes, 0..) |*pipe, opened| {
        errdefer for (pipes[0..opened]) |earlier| closePipe(earlier);
        pipe.* = try testPipe();
    }
    defer for (pipes) |pipe| closePipe(pipe);
    for (pipes) |pipe| try writeByte(pipe[1]);
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var pair: Pair = .{ .loop = &event_loop };
    event_loop.removeFd(try event_loop.addFd(pipes[0][0], .{ .readable = true }, &pair, Pair.onRemoved));
    for (&pair.handles, pipes[1..]) |*handle, pipe| {
        handle.* = try event_loop.addFd(pipe[0], .{ .readable = true }, &pair, Pair.onReady);
    }

    try runUntilStopped(&event_loop);

    try testing.expectEqual(1, pair.calls);
}

test "loop fires one-shot timers in deadline order" {
    const Order = struct {
        loop: *loop.Loop,
        fired_ms: [3]u32 = @splat(0),
        count: usize = 0,

        const Self = @This();
        const Timer = struct { order: *Self, after_ms: u32 };

        fn onFire(ctx: *anyopaque) void {
            const timer: *Timer = @ptrCast(@alignCast(ctx));
            const order = timer.order;
            order.fired_ms[order.count] = timer.after_ms;
            order.count += 1;
            if (order.count == order.fired_ms.len) order.loop.stop();
        }
    };
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var order: Order = .{ .loop = &event_loop };
    // Added out of deadline order. The order holds unless the test thread
    // stalls for 30 ms between the last two calls.
    var timers = [_]Order.Timer{
        .{ .order = &order, .after_ms = 2 },
        .{ .order = &order, .after_ms = 60 },
        .{ .order = &order, .after_ms = 30 },
    };
    for (&timers) |*timer| _ = try event_loop.addTimer(timer.after_ms, timer, Order.onFire);

    try runUntilStopped(&event_loop);

    try testing.expectEqual([3]u32{ 2, 30, 60 }, order.fired_ms);
}

test "loop cancelTimer stops a pending timer and ignores stale handles" {
    const Timers = struct {
        loop: *loop.Loop,
        cancelled: loop.TimerHandle = undefined,
        first: loop.TimerHandle = undefined,
        later: loop.TimerHandle = undefined,
        fired: [4]u8 = @splat(0),
        count: usize = 0,

        fn record(ctx: *anyopaque, name: u8) *@This() {
            const timers: *@This() = @ptrCast(@alignCast(ctx));
            timers.fired[timers.count] = name;
            timers.count += 1;
            return timers;
        }

        fn onCancelled(ctx: *anyopaque) void {
            _ = record(ctx, 'c');
        }

        fn onLater(ctx: *anyopaque) void {
            _ = record(ctx, 'l');
        }

        fn onFirst(ctx: *anyopaque) void {
            const timers = record(ctx, 'f');
            // Reuses a freed slot, which the stale handles below must not reach.
            _ = timers.loop.addTimer(1, timers, onLast) catch return timers.loop.stop();
            timers.loop.cancelTimer(timers.cancelled);
            timers.loop.cancelTimer(timers.first);
            timers.loop.cancelTimer(timers.later);
        }

        fn onLast(ctx: *anyopaque) void {
            record(ctx, 's').loop.stop();
        }
    };
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var timers: Timers = .{ .loop = &event_loop };
    timers.cancelled = try event_loop.addTimer(1, &timers, Timers.onCancelled);
    timers.first = try event_loop.addTimer(1, &timers, Timers.onFirst);
    timers.later = try event_loop.addTimer(50, &timers, Timers.onLater);
    event_loop.cancelTimer(timers.cancelled);

    try runUntilStopped(&event_loop);

    try testing.expectEqualStrings("fs", timers.fired[0..timers.count]);
}

test "loop wake from another thread runs on_wake on the loop's thread" {
    const Waker = struct {
        fn run(event_loop: *loop.Loop, done: *std.atomic.Value(bool)) void {
            for (0..1000) |_| event_loop.wake();
            done.store(true, .release);
            event_loop.wake();
        }

        fn finished(probe: *Probe) bool {
            return probe.waker_finished.load(.acquire);
        }
    };
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Waker.finished };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    const thread = try std.Thread.spawn(.{}, Waker.run, .{ &event_loop, &probe.waker_finished });
    defer thread.join();

    try runUntilStopped(&event_loop);

    try testing.expectEqual(std.Thread.getCurrentId(), probe.wake_thread.?);
}

test "loop wake from a signal handler runs on_wake" {
    const Handler = struct {
        var event_loop: loop.Loop = undefined;

        fn handle(_: posix.SIG) callconv(.c) void {
            event_loop.wake();
        }

        fn interrupt(thread: std.c.pthread_t) void {
            _ = std.c.pthread_kill(thread, .USR1);
        }

        fn woken(probe: *Probe) bool {
            return probe.wakes > 0;
        }
    };
    var probe: Probe = .{ .loop = &Handler.event_loop, .done = Handler.woken };
    try Handler.event_loop.init(probe.handlers());
    defer Handler.event_loop.deinit();
    const action: posix.Sigaction = .{ .handler = .{ .handler = &Handler.handle }, .mask = posix.sigemptyset(), .flags = posix.SA.RESTART };
    var previous: posix.Sigaction = undefined;
    posix.sigaction(.USR1, &action, &previous);
    defer posix.sigaction(.USR1, &previous, null);
    // Sent from another thread, so it can land while the loop waits.
    const thread = try std.Thread.spawn(.{}, Handler.interrupt, .{std.c.pthread_self()});
    defer thread.join();

    try runUntilStopped(&Handler.event_loop);

    try testing.expectEqual(std.Thread.getCurrentId(), probe.wake_thread.?);
}

test "loop turns SIGINT and SIGTERM into on_signal and restores the old handlers" {
    const Sender = struct {
        fn send() void {
            const pid = std.c.getpid();
            _ = std.c.kill(pid, .INT);
            _ = std.c.kill(pid, .TERM);
        }

        fn both(probe: *Probe) bool {
            return probe.signals.eql(.full);
        }
    };
    var before: std.enums.EnumArray(loop.Signal, posix.Sigaction) = undefined;
    for (std.enums.values(loop.Signal)) |signal| posix.sigaction(signal_numbers.get(signal), null, before.getPtr(signal));
    {
        var event_loop: loop.Loop = undefined;
        var probe: Probe = .{ .loop = &event_loop, .done = Sender.both };
        try event_loop.init(probe.handlers());
        defer event_loop.deinit();
        const thread = try std.Thread.spawn(.{}, Sender.send, .{});
        defer thread.join();

        try runUntilStopped(&event_loop);

        try testing.expectEqual(0, probe.wakes);
    }
    for (std.enums.values(loop.Signal)) |signal| {
        var after: posix.Sigaction = undefined;
        posix.sigaction(signal_numbers.get(signal), null, &after);
        try testing.expectEqual(before.get(signal).handler.handler, after.handler.handler);
    }
}

test "loop addFd and addTimer fail once their tables are full" {
    var pipes: [loop.fd_max_count / 2][2]posix.fd_t = undefined;
    for (&pipes, 0..) |*pipe, opened| {
        errdefer for (pipes[0..opened]) |earlier| closePipe(earlier);
        pipe.* = try testPipe();
    }
    defer for (pipes) |pipe| closePipe(pipe);
    const fds: *const [loop.fd_max_count]posix.fd_t = @ptrCast(&pipes);
    var event_loop: loop.Loop = undefined;
    var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
    try event_loop.init(probe.handlers());
    defer event_loop.deinit();
    var unused: u8 = 0;

    // The loop's own pipe holds one fd slot.
    var fd_handles: [loop.fd_max_count - 1]loop.FdHandle = undefined;
    for (&fd_handles, fds[0..fd_handles.len]) |*handle, fd| {
        handle.* = try event_loop.addFd(fd, .{ .readable = true }, &unused, ignoreReady);
    }
    const last_fd = fds[fd_handles.len];
    try testing.expectError(error.TooManyFds, event_loop.addFd(last_fd, .{ .readable = true }, &unused, ignoreReady));
    event_loop.removeFd(fd_handles[0]);
    _ = try event_loop.addFd(last_fd, .{ .readable = true }, &unused, ignoreReady);

    var timer_handles: [loop.timer_max_count]loop.TimerHandle = undefined;
    for (&timer_handles) |*handle| handle.* = try event_loop.addTimer(never_ms, &unused, ignoreFire);
    try testing.expectError(error.TooManyTimers, event_loop.addTimer(never_ms, &unused, ignoreFire));
    event_loop.cancelTimer(timer_handles[0]);
    _ = try event_loop.addTimer(never_ms, &unused, ignoreFire);
}

test "loop refuses a second Loop, and leaves nothing on the run loop after that or deinit" {
    const OnThread = struct {
        /// The main thread's run loop always serves the main dispatch queue, so
        /// only another thread's can be seen to be empty.
        fn check(result: *anyerror!RunResult) void {
            result.* = registerThenRelease();
        }

        fn registerThenRelease() !RunResult {
            const pipe = try testPipe();
            defer closePipe(pipe);
            {
                var event_loop: loop.Loop = undefined;
                var probe: Probe = .{ .loop = &event_loop, .done = Probe.never };
                try event_loop.init(probe.handlers());
                defer event_loop.deinit();
                _ = try event_loop.addFd(pipe[0], .{ .readable = true }, &probe, ignoreReady);
                _ = try event_loop.addTimer(never_ms, &probe, ignoreFire);
                var second: loop.Loop = undefined;
                try testing.expectError(error.LoopExists, second.init(probe.handlers()));
                try testing.expectEqual(.timed_out, CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, 1));
            }
            return CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, 1);
        }
    };
    var result: anyerror!RunResult = error.NotRun;
    const thread = try std.Thread.spawn(.{}, OnThread.check, .{&result});
    thread.join();
    try testing.expectEqual(.finished, try result);
}
