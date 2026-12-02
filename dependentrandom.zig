const std = @import("std");
const constant = @import("constant.zig");

/// The dependent-random constant for a chance (0…1): see constant.zig.
pub const constantOf = constant.constantOf;
/// Long-run success frequency of a constant: see constant.zig.
pub const frequencyOf = constant.frequency;

pub const ChanceError = error{
    EmptyEvent,
    TooManyOptions,
    InvalidChance,
    ZeroChanceSum,
};

pub fn DependentRandom(event_options_capacity: usize) type {
    if (event_options_capacity == 0) @compileError("event options capacity must be greater than zero");

    return struct {
        const This = @This();
        const Multi = MultiData(event_options_capacity);

        weights_buffer: [event_options_capacity]f64 = undefined,
        singles: std.ArrayList(SingleData),
        multis: std.ArrayList(Multi),
        free_singles: std.ArrayList(usize),
        free_multis: std.ArrayList(usize),

        random: std.Random.Xoshiro256,
        allocator: std.mem.Allocator,

        pub const RollConfig = struct {
            ignored: ?[]const bool = null,
        };

        pub const ValidationError = ChanceError;

        pub const SingleEvent = struct {
            id: usize,

            pub fn roll(event: SingleEvent, random: *This) bool {
                return random.rollSingle(event.id);
            }

            pub fn reset(event: SingleEvent, random: *This, chance: f32) ChanceError!void {
                random.singles.items[event.id] = .{ .constant = try singleConstant(chance) };
            }

            /// Frees the event's slot for the next `register`; the handle must not be used after.
            pub fn unregister(event: SingleEvent, random: *This) void {
                random.free_singles.append(random.allocator, event.id) catch {};
            }
        };

        pub const MultiEvent = struct {
            id: usize,

            pub fn roll(event: MultiEvent, random: *This, config: RollConfig) ?usize {
                return random.rollMulti(event.id, config);
            }

            pub fn getCount(event: MultiEvent, random: *const This) usize {
                return random.multis.items[event.id].count;
            }

            pub fn reset(event: MultiEvent, random: *This, chances: []const f32) ChanceError!void {
                random.multis.items[event.id] = try Multi.weighted(chances);
            }

            pub fn resetEqual(event: MultiEvent, random: *This, count: usize) ChanceError!void {
                random.multis.items[event.id] = try Multi.equal(count);
            }

            /// Frees the event's slot for the next `registerMulti`; the handle must not be used after.
            pub fn unregister(event: MultiEvent, random: *This) void {
                random.free_multis.append(random.allocator, event.id) catch {};
            }
        };

        pub fn init(allocator: std.mem.Allocator, seed: u64) This {
            return This{
                .singles = .empty,
                .multis = .empty,
                .free_singles = .empty,
                .free_multis = .empty,
                .random = std.Random.DefaultPrng.init(seed),
                .allocator = allocator,
            };
        }

        pub fn deinit(random: *This) void {
            random.singles.deinit(random.allocator);
            random.multis.deinit(random.allocator);
            random.free_singles.deinit(random.allocator);
            random.free_multis.deinit(random.allocator);
        }

        /// One yes/no event; `chance` is 0…1 (above 1 always succeeds).
        pub fn register(random: *This, chance: f32) !SingleEvent {
            const data: SingleData = .{ .constant = try singleConstant(chance) };
            if (random.free_singles.pop()) |id| {
                random.singles.items[id] = data;
                return .{ .id = id };
            }
            try random.singles.append(random.allocator, data);
            return .{ .id = random.singles.items.len - 1 };
        }

        pub fn registerMulti(random: *This, chances: []const f32) !MultiEvent {
            return random.addMulti(try Multi.weighted(chances));
        }

        pub fn registerMultiEqual(random: *This, count: usize) !MultiEvent {
            return random.addMulti(try Multi.equal(count));
        }

        fn addMulti(random: *This, data: Multi) !MultiEvent {
            if (random.free_multis.pop()) |id| {
                random.multis.items[id] = data;
                return .{ .id = id };
            }
            try random.multis.append(random.allocator, data);
            return .{ .id = random.multis.items.len - 1 };
        }

        fn singleConstant(chance: f32) ChanceError!f32 {
            if (!std.math.isFinite(chance) or chance < 0) return error.InvalidChance;
            return @floatCast(constantOf(chance));
        }

        fn rollSingle(random: *This, id: usize) bool {
            const event = &random.singles.items[id];
            const chance = @as(f64, event.constant) * (@as(f64, @floatFromInt(event.misses)) + 1);
            const hit = chance > random.random.random().float(f64);
            event.misses = if (hit) 0 else event.misses +| 1;
            return hit;
        }

        fn rollMulti(random: *This, id: usize, config: RollConfig) ?usize {
            const event = &random.multis.items[id];

            var sum: f64 = 0;
            var last_eligible: ?usize = null;
            for (0..event.count) |i| {
                if (isIgnored(config, i)) {
                    random.weights_buffer[i] = 0;
                    continue;
                }
                const weight = @as(f64, event.constants[i]) * (@as(f64, @floatFromInt(event.misses[i])) + 1);
                random.weights_buffer[i] = weight;
                if (weight > 0) {
                    sum += weight;
                    last_eligible = i;
                }
            }
            // Rounding can leave the value past every weight: fall back to an option that may be picked.
            var result = last_eligible orelse return null;

            var value = random.random.random().float(f64) * sum;
            for (0..event.count) |i| {
                const weight = random.weights_buffer[i];
                if (weight == 0) continue;
                if (weight > value) {
                    result = i;
                    break;
                }
                value -= weight;
            }

            for (0..event.count) |i| {
                if (isIgnored(config, i)) continue;
                event.misses[i] = if (i == result) 0 else event.misses[i] +| 1;
            }
            return result;
        }

        fn isIgnored(config: RollConfig, index: usize) bool {
            const ignored = config.ignored orelse return false;
            return index < ignored.len and ignored[index];
        }
    };
}

const SingleData = struct {
    constant: f32,
    misses: u32 = 0,
};

fn MultiData(capacity: usize) type {
    return struct {
        const This = @This();

        constants: [capacity]f32,
        misses: [capacity]u16,
        count: usize,

        fn empty(count: usize) ChanceError!This {
            if (count == 0) return error.EmptyEvent;
            if (count > capacity) return error.TooManyOptions;
            return .{
                .constants = std.mem.zeroes([capacity]f32),
                .misses = std.mem.zeroes([capacity]u16),
                .count = count,
            };
        }

        fn weighted(chances: []const f32) ChanceError!This {
            var data = try empty(chances.len);
            var sum: f32 = 0;
            for (chances) |chance| {
                if (!std.math.isFinite(chance) or chance < 0) return error.InvalidChance;
                sum += chance;
            }
            if (!std.math.isFinite(sum)) return error.InvalidChance;
            if (sum == 0) return error.ZeroChanceSum;

            for (chances, 0..) |chance, i| {
                // Equal weights share one search.
                data.constants[i] = if (i > 0 and chance == chances[i - 1])
                    data.constants[i - 1]
                else
                    @floatCast(constantOf(chance / sum));
            }
            return data;
        }

        fn equal(count: usize) ChanceError!This {
            var data = try empty(count);
            const shared: f32 = @floatCast(constantOf(1 / @as(f64, @floatFromInt(count))));
            for (0..count) |i| data.constants[i] = shared;
            return data;
        }
    };
}

const testing = std.testing;

test {
    _ = constant;
}

test "single" {
    var random = DependentRandom(4).init(testing.allocator, 123);
    defer random.deinit();

    const event = try random.register(0);
    const true_event = try random.register(100);
    try testing.expectEqual(0, random.singles.items[event.id].constant);
    try testing.expectEqual(1, random.singles.items[true_event.id].constant);
    try testing.expectEqual(false, event.roll(&random));
    try testing.expectEqual(true, true_event.roll(&random));
}

test "single frequency matches the chance and streaks are shorter than independent rolls" {
    const count = 1_000_000;
    for ([_]f32{ 0.05, 0.25, 0.33, 0.5, 0.75 }) |chance| {
        var dependent_random = DependentRandom(1).init(testing.allocator, 123);
        defer dependent_random.deinit();
        var normal_random = std.Random.DefaultPrng.init(123);
        const event = try dependent_random.register(chance);

        var hits: usize = 0;
        var dependent_streak = Streak{};
        var normal_streak = Streak{};
        for (0..count) |_| {
            const dependent_result = event.roll(&dependent_random);
            if (dependent_result) hits += 1;
            dependent_streak.add(dependent_result);
            normal_streak.add(chance > normal_random.random().float(f32));
        }

        const frequency = @as(f64, @floatFromInt(hits)) / count;
        try testing.expectApproxEqAbs(@as(f64, chance), frequency, 0.002);
        try testing.expect(dependent_streak.longest < normal_streak.longest);
    }
}

test "multy" {
    var random = DependentRandom(4).init(testing.allocator, 123);
    defer random.deinit();

    var weights = [_]f32{ 100, 200, 700 };
    const event = try random.registerMulti(&weights);
    try testing.expectEqual(3, event.getCount(&random));
    try testing.expectApproxEqAbs(constantOf(0.1), random.multis.items[event.id].constants[0], 1e-7);
    try testing.expectApproxEqAbs(constantOf(0.7), random.multis.items[event.id].constants[2], 1e-7);

    const count = 1_000_000;
    var results: [weights.len]f32 = std.mem.zeroes([weights.len]f32);
    for (0..count) |_| {
        results[event.roll(&random, .{}) orelse unreachable] += 1;
    }
    try testing.expectApproxEqAbs(0.1, results[0] / count, 0.002);
    try testing.expectApproxEqAbs(0.2, results[1] / count, 0.002);
    try testing.expectApproxEqAbs(0.7, results[2] / count, 0.002);
}

test "multi equal" {
    var random = DependentRandom(4).init(testing.allocator, 123);
    defer random.deinit();

    const event = try random.registerMultiEqual(3);
    try testing.expectEqual(3, event.getCount(&random));

    const count = 1_000_000;
    var results: [3]f32 = std.mem.zeroes([3]f32);
    for (0..count) |_| {
        results[event.roll(&random, .{}) orelse unreachable] += 1;
    }
    for (results) |result| try testing.expectApproxEqAbs(0.333, result / count, 0.002);
}

test "multi equal ignores options without changing remaining chances" {
    var random = DependentRandom(3).init(testing.allocator, 123);
    defer random.deinit();

    const event = try random.registerMultiEqual(3);
    const ignored = [_]bool{ false, true, false };
    const count = 1_000_000;
    var results: [3]f32 = std.mem.zeroes([3]f32);

    for (0..count) |_| {
        const result = event.roll(&random, .{ .ignored = &ignored }) orelse unreachable;
        results[result] += 1;
    }

    try testing.expectEqual(0, results[1]);
    try testing.expectApproxEqAbs(0.5, results[0] / count, 0.002);
    try testing.expectApproxEqAbs(0.5, results[2] / count, 0.002);
}

test "multi never picks an ignored or zero-weight option" {
    var random = DependentRandom(4).init(testing.allocator, 7);
    defer random.deinit();

    const event = try random.registerMulti(&.{ 0, 5, 5, 0 });
    const ignored = [_]bool{ false, true, false, false };
    for (0..100_000) |_| {
        try testing.expectEqual(2, event.roll(&random, .{ .ignored = &ignored }).?);
    }
    const all_ignored = [_]bool{ true, true, true, true };
    try testing.expectEqual(null, event.roll(&random, .{ .ignored = &all_ignored }));
}

test "multi with one option always picks it" {
    var random = DependentRandom(2).init(testing.allocator, 1);
    defer random.deinit();

    const event = try random.registerMultiEqual(1);
    for (0..1000) |_| try testing.expectEqual(0, event.roll(&random, .{}).?);
}

test "reset and reset equal keep the same scale" {
    var random = DependentRandom(8).init(testing.allocator, 1);
    defer random.deinit();

    const event = try random.registerMultiEqual(3);
    const registered = random.multis.items[event.id].constants;
    try event.resetEqual(&random, 3);
    try testing.expectEqual(registered, random.multis.items[event.id].constants);
    try event.reset(&random, &.{ 1, 1, 1 });
    for (0..3) |i| try testing.expectApproxEqRel(registered[i], random.multis.items[event.id].constants[i], 1e-6);
}

test "validation" {
    var random = DependentRandom(2).init(testing.allocator, 1);
    defer random.deinit();

    try testing.expectError(error.InvalidChance, random.register(std.math.nan(f32)));
    try testing.expectError(error.InvalidChance, random.register(-0.1));
    try testing.expectError(error.EmptyEvent, random.registerMulti(&.{}));
    try testing.expectError(error.TooManyOptions, random.registerMultiEqual(3));
    try testing.expectError(error.InvalidChance, random.registerMulti(&.{ 1, std.math.inf(f32) }));
    try testing.expectError(error.ZeroChanceSum, random.registerMulti(&.{ 0, 0 }));
    const event = try random.register(0.5);
    try testing.expectError(error.InvalidChance, event.reset(&random, std.math.nan(f32)));
}

test "unregistered slots are reused" {
    var random = DependentRandom(4).init(testing.allocator, 1);
    defer random.deinit();

    for (0..1000) |_| {
        const crit = try random.register(0.25);
        const loot = try random.registerMultiEqual(4);
        _ = crit.roll(&random);
        _ = loot.roll(&random, .{});
        crit.unregister(&random);
        loot.unregister(&random);
    }
    try testing.expectEqual(1, random.singles.items.len);
    try testing.expectEqual(1, random.multis.items.len);
}

test "a single event takes 8 bytes whatever the options capacity" {
    try testing.expectEqual(8, @sizeOf(SingleData));
}

const Streak = struct {
    last: ?bool = null,
    current: usize = 0,
    longest: usize = 0,

    fn add(streak: *Streak, result: bool) void {
        if (streak.last == result) {
            streak.current += 1;
        } else {
            streak.last = result;
            streak.current = 1;
        }
        streak.longest = @max(streak.longest, streak.current);
    }
};
