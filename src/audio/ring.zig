//! Lock-free sample ring from the audio thread (the only producer) to the core thread
//! (the only consumer), ROADMAP.md section 4.3. The producer never waits: when the ring
//! is full it overwrites the oldest samples, and the consumer skips and counts them.
//!
//! Each counter has one writer, so neither side ever moves the other's index. A push
//! advances `claimed_samples`, writes its slots, then advances `written_samples`. A pop
//! copies from behind `written_samples`, then rereads `claimed_samples`: a copied slot
//! more than a ring's length behind the claim may already hold the next lap's sample,
//! so the pop drops it with everything older.

const std = @import("std");

pub const Ring = struct {
    /// A position counts samples since the ring was made and never wraps; its slot is the
    /// position modulo the capacity. A pop reads only positions that a push has written.
    slots: [capacity_samples]std.atomic.Value(f32) = undefined,
    /// Samples a push has started writing. Only push stores it.
    claimed_samples: std.atomic.Value(u64) = .init(0),
    /// Samples a push has finished writing. Only push stores it.
    written_samples: std.atomic.Value(u64) = .init(0),
    /// Samples a pop has returned or dropped. Consumer thread only.
    read_samples: u64 = 0,
    /// Samples overwritten before the consumer read them, counted by the pop that skips
    /// them. Consumer thread only.
    dropped_samples: u64 = 0,

    /// 2 s at 16 kHz. A power of two, so the slot is the position's low bits.
    const capacity_samples = 32768;
    const SlotIndex = std.math.IntFittingRange(0, capacity_samples - 1);

    comptime {
        std.debug.assert(std.math.isPowerOfTwo(capacity_samples));
    }

    /// Producer thread only. Runs in the audio callback, so it never allocates, locks,
    /// logs, or makes a system call (R2.3).
    pub fn push(ring: *Ring, samples: []const f32) void {
        const start = ring.written_samples.load(.monotonic);
        const end = start + samples.len;
        ring.claimed_samples.store(end, .monotonic);
        // Release: a pop that reads this value also sees the claim stored above, so it
        // can tell the slot holds a newer lap.
        for (samples, 0..) |sample, i| ring.slot(start + i).store(sample, .release);
        // Release: a pop that sees `end` sees every slot written before it.
        ring.written_samples.store(end, .release);
    }

    /// Consumer thread only. Copies the oldest unread samples into `out` and returns the
    /// part of `out` that holds them, oldest first. It can be empty while samples remain
    /// if the producer overwrote the whole copy; the next pop continues.
    pub fn pop(ring: *Ring, out: []f32) []f32 {
        // Acquire pairs with the release of `written_samples` in push.
        const written = ring.written_samples.load(.acquire);
        const start = @max(ring.read_samples, written -| capacity_samples);
        const copied: usize = @intCast(@min(written - start, out.len));
        // Acquire pairs with the slot's release in push: if a copied slot holds a newer
        // lap, the claim load below sees that lap's claim.
        for (out[0..copied], 0..) |*sample, i| sample.* = ring.slot(start + i).load(.acquire);
        const claimed = ring.claimed_samples.load(.monotonic);
        const end = start + copied;
        const kept_start = std.math.clamp(claimed -| capacity_samples, start, end);
        ring.dropped_samples += kept_start - ring.read_samples;
        ring.read_samples = end;
        return out[@intCast(kept_start - start)..copied];
    }

    fn slot(ring: *Ring, position: u64) *std.atomic.Value(f32) {
        return &ring.slots[@as(SlotIndex, @truncate(position))];
    }
};

/// Test samples carry their position, so a check can tell order, duplicates and drops
/// apart. f32 holds every integer up to 2^24 exactly.
fn positionSample(position: u64) f32 {
    std.debug.assert(position <= 1 << 24);
    return @floatFromInt(position);
}

fn pushPositions(ring: *Ring, first: u64, count: usize, chunk_samples: usize) void {
    var chunk: [1024]f32 = undefined;
    var pushed: usize = 0;
    while (pushed < count) {
        const len = @min(chunk_samples, chunk.len, count - pushed);
        for (chunk[0..len], 0..) |*sample, i| sample.* = positionSample(first + pushed + i);
        ring.push(chunk[0..len]);
        pushed += len;
    }
}

/// Pops until the ring is empty and checks that it held `count` samples from `first` on.
fn expectPopPositions(ring: *Ring, first: u64, count: usize, out: []f32) !void {
    var next = first;
    while (true) {
        const got = ring.pop(out);
        if (got.len == 0) break;
        for (got) |sample| {
            try std.testing.expectEqual(positionSample(next), sample);
            next += 1;
        }
    }
    try std.testing.expectEqual(first + count, next);
}

test "ring pops samples in push order across partial pops and the wrap" {
    var ring: Ring = .{};
    var out: [100]f32 = undefined;
    try std.testing.expectEqual(0, ring.pop(&out).len);

    pushPositions(&ring, 0, 250, 7);
    try expectPopPositions(&ring, 0, 250, &out);
    // The next 500 positions cross the end of the slots and start over at slot 0.
    const before_wrap = Ring.capacity_samples - 250;
    pushPositions(&ring, 250, before_wrap - 250, 1024);
    try expectPopPositions(&ring, 250, before_wrap - 250, &out);
    pushPositions(&ring, before_wrap, 500, 320);
    try expectPopPositions(&ring, before_wrap, 500, &out);
    try std.testing.expectEqual(0, ring.dropped_samples);
}

test "ring overflow drops the oldest samples, counts them, and keeps the newest" {
    var ring: Ring = .{};
    var out: [4096]f32 = undefined;
    const overflow_samples = 1000;
    const pushed_samples = Ring.capacity_samples + overflow_samples;

    pushPositions(&ring, 0, pushed_samples, 320);
    try expectPopPositions(&ring, overflow_samples, Ring.capacity_samples, &out);
    try std.testing.expectEqual(overflow_samples, ring.dropped_samples);

    // With room again, nothing more is dropped.
    pushPositions(&ring, pushed_samples, 10, 320);
    try expectPopPositions(&ring, pushed_samples, 10, &out);
    try std.testing.expectEqual(overflow_samples, ring.dropped_samples);
}

test "ring push larger than the ring keeps its newest samples" {
    var ring: Ring = .{};
    const pushed_samples = 2 * Ring.capacity_samples + 7;
    const samples = try std.testing.allocator.alloc(f32, pushed_samples);
    defer std.testing.allocator.free(samples);
    for (samples, 0..) |*sample, position| sample.* = positionSample(position);

    ring.push(samples);
    var out: [4096]f32 = undefined;
    try expectPopPositions(&ring, pushed_samples - Ring.capacity_samples, Ring.capacity_samples, &out);
    try std.testing.expectEqual(pushed_samples - Ring.capacity_samples, ring.dropped_samples);
}

test "ring drops what a push in progress may have overwritten" {
    var ring: Ring = .{};
    var out: [Ring.capacity_samples]f32 = undefined;
    pushPositions(&ring, 0, Ring.capacity_samples, 1024);

    // Stop a 5-sample push after its claim and 3 of its slots, as if the consumer popped
    // between two of the producer's stores. Those slots held positions 0 to 2.
    const pushing_samples = 5;
    const push_start = Ring.capacity_samples;
    ring.claimed_samples.store(push_start + pushing_samples, .monotonic);
    for (push_start..push_start + 3) |position| {
        ring.slot(position).store(positionSample(position), .release);
    }

    // The pop copies the whole ring and keeps only the positions the push cannot reach.
    const got = ring.pop(&out);
    try std.testing.expectEqual(Ring.capacity_samples - pushing_samples, got.len);
    for (got, pushing_samples..) |sample, position| {
        try std.testing.expectEqual(positionSample(position), sample);
    }
    try std.testing.expectEqual(pushing_samples, ring.dropped_samples);

    // Finish the push: its samples arrive and nothing more is dropped.
    for (push_start + 3..push_start + pushing_samples) |position| {
        ring.slot(position).store(positionSample(position), .release);
    }
    ring.written_samples.store(push_start + pushing_samples, .release);
    try expectPopPositions(&ring, push_start, pushing_samples, &out);
    try std.testing.expectEqual(pushing_samples, ring.dropped_samples);
}

const stress_samples = 1 << 21;

fn produceStress(ring: *Ring, done: *std.atomic.Value(bool)) void {
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    var pushed: usize = 0;
    while (pushed < stress_samples) {
        const len = @min(random.intRangeAtMost(usize, 1, 1024), stress_samples - pushed);
        pushPositions(ring, pushed, len, len);
        pushed += len;
    }
    // Release: a consumer that sees `done` sees the last push.
    done.store(true, .release);
}

/// Waits until the producer has overrun the consumer, or has finished.
fn awaitOverrun(ring: *Ring, done: *const std.atomic.Value(bool)) void {
    while (ring.written_samples.load(.monotonic) - ring.read_samples <= Ring.capacity_samples and
        !done.load(.monotonic)) std.atomic.spinLoopHint();
}

test "ring stress: a concurrent consumer gets every sample in order, apart from counted drops" {
    var ring: Ring = .{};
    var done: std.atomic.Value(bool) = .init(false);
    const producer = try std.Thread.spawn(.{}, produceStress, .{ &ring, &done });
    defer producer.join();

    var prng: std.Random.DefaultPrng = .init(2);
    const random = prng.random();
    var out: [4096]f32 = undefined;
    var next: u64 = 0;
    var pops: usize = 0;
    while (true) : (pops += 1) {
        // Fall behind now and then, so overflow happens while the producer runs. The
        // first time is at position 0, and the stress pushes more than a ring's length.
        if (pops % 256 == 0) awaitOverrun(&ring, &done);
        // Acquire pairs with the release in produceStress.
        const finished = done.load(.acquire);
        const dropped_before = ring.dropped_samples;
        const got = ring.pop(out[0..random.intRangeAtMost(usize, 1, out.len)]);
        // Drops come before what a pop returns, so the returned samples continue after them.
        next += ring.dropped_samples - dropped_before;
        for (got) |sample| {
            try std.testing.expectEqual(positionSample(next), sample);
            next += 1;
        }
        if (got.len == 0 and finished) break;
    }
    try std.testing.expectEqual(stress_samples, next);
    try std.testing.expect(ring.dropped_samples > 0);
}
