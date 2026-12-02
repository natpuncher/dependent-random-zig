const std = @import("std");

const SearchSteps = 64;
const NegligibleTail = 1e-16;

/// Long-run success frequency of a dependent roll whose chance is `constant * n` on the n-th attempt
/// after the last success: 1 / expected attempts per success.
pub fn frequency(constant: f64) f64 {
    if (constant <= 0) return 0;
    if (constant >= 1) return 1;
    var expected: f64 = 0;
    var survive: f64 = 1;
    var n: f64 = 1;
    while (survive > NegligibleTail) : (n += 1) {
        expected += survive;
        const chance = constant * n;
        if (chance >= 1) break;
        survive *= 1 - chance;
    }
    return 1 / expected;
}

/// The constant whose long-run frequency equals `chance` (0…1): binary search over `frequency`,
/// which grows with the constant. Called on register and reset, not per roll.
pub fn constantOf(chance: f64) f64 {
    if (!(chance > 0)) return 0;
    if (chance >= 1) return 1;
    var low: f64 = 0;
    var high: f64 = chance;
    for (0..SearchSteps) |_| {
        const middle = (low + high) / 2;
        if (frequency(middle) < chance) low = middle else high = middle;
    }
    return (low + high) / 2;
}

const testing = std.testing;

test "constant: the frequency of the constant equals the chance" {
    var index: usize = 1;
    while (index < 1000) : (index += 1) {
        const chance = @as(f64, @floatFromInt(index)) / 1000;
        try testing.expectApproxEqRel(chance, frequency(constantOf(chance)), 1e-12);
    }
    for ([_]f64{ 0.0001, 0.0015, 0.0005, 0.9999 }) |chance| {
        try testing.expectApproxEqRel(chance, frequency(constantOf(chance)), 1e-12);
    }
}

test "constant: known PRD constants" {
    try testing.expectApproxEqAbs(0.0038016583, constantOf(0.05), 1e-9);
    try testing.expectApproxEqAbs(0.0147458448, constantOf(0.10), 1e-9);
    try testing.expectApproxEqAbs(0.0847440910, constantOf(0.25), 1e-9);
    try testing.expectApproxEqAbs(0.3021030253, constantOf(0.50), 1e-9);
}

test "constant: close to the former chances table" {
    // Values of the table that chances.zig held before the constant was computed (step 0.0001). The table
    // drifted from its own chances by up to 0.85 % in frequency at the smallest chances; from 1 % up the
    // constants agree within 0.6 %.
    const Former = struct { chance: f64, constant: f64 };
    for ([_]Former{
        .{ .chance = 0.01, .constant = 0.00015583005710997425 },
        .{ .chance = 0.05, .constant = 0.0038035251676748266 },
        .{ .chance = 0.10, .constant = 0.014751435272515715 },
        .{ .chance = 0.25, .constant = 0.08468627918034594 },
        .{ .chance = 0.33, .constant = 0.1417973601476903 },
        .{ .chance = 0.50, .constant = 0.30203127085377346 },
        .{ .chance = 0.75, .constant = 0.6666726314063172 },
        .{ .chance = 0.90, .constant = 0.8889104239657133 },
        .{ .chance = 0.9999, .constant = 0.9998997189075576 },
    }) |former| {
        try testing.expectApproxEqRel(former.constant, constantOf(former.chance), 0.006);
    }
}

test "constant: edges" {
    try testing.expectEqual(0, constantOf(0));
    try testing.expectEqual(0, constantOf(-1));
    try testing.expectEqual(0, constantOf(std.math.nan(f64)));
    try testing.expectEqual(1, constantOf(1));
    try testing.expectEqual(1, constantOf(5));
}
