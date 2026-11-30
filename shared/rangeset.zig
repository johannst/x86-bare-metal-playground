// SPDX-License-Identifier: MIT
//
// Copyright (c) 2025, Johannes Stoelp <dev@memzero.de>

const std = @import("std");

/// An inclusive range.
/// Using C abi as this will be shared between 32 and 64 bit code at runtime.
pub const Range = extern struct {
    start: u64,
    end: u64,

    fn overlaps(self: Range, other: Range) bool {
        return self.start <= other.end and self.end >= other.start;
    }

    fn touches(self: Range, other: Range) bool {
        return self.start == other.end +| 1 or self.end +| 1 == other.start;
    }

    fn contains(self: Range, other: Range) bool {
        return self.start <= other.start and self.end >= other.end;
    }

    fn encloses(self: Range, other: Range) bool {
        return self.start < other.start and self.end > other.end;
    }
};

/// A set of non-overlapping ranges with at most N ranges.
/// Using C abi as this will be shared between 32 and 64 bit code at runtime.
pub fn RangeSet(comptime N: u8) type {
    return extern struct {
        ranges: [N]Range,
        used: u8,

        pub const init: @This() = std.mem.zeroes(@This());

        fn push(self: *@This(), r: Range) !void {
            if (self.used == N)
                return error.OutOfRanges;
            self.ranges[self.used] = r;
            self.used += 1;
        }

        fn pop(self: *@This(), idx: usize) !void {
            std.debug.assert(idx < self.used);
            // If idx points into the middle of the ranges, move following
            // ranges after idx one slot forward.
            if (idx < self.used - 1)
                @memmove(self.ranges[idx .. self.used - 1], self.ranges[idx + 1 .. self.used]);
            self.used -= 1;
        }

        pub fn insert(self: *@This(), in_range: Range) !void {
            std.debug.assert(in_range.end >= in_range.start);

            var new_range = in_range;
            // Merge all ranges that touch or overlap with in_range.
            restart: while (true) {
                for (self.ranges[0..self.used], 0..) |range, idx| {
                    if (!new_range.overlaps(range) and !new_range.touches(range))
                        continue;
                    new_range.start = @min(range.start, new_range.start);
                    new_range.end = @max(range.end, new_range.end);
                    try self.pop(idx);
                    continue :restart;
                }
                break;
            }
            try self.push(new_range);
        }

        pub fn remove(self: *@This(), rm_range: Range) !void {
            std.debug.assert(rm_range.end >= rm_range.start);

            restart: while (true) {
                // Remove or adjust all ranges that overlap with rm_range.
                for (self.ranges[0..self.used], 0..) |*range, idx| {
                    if (!range.overlaps(rm_range))
                        continue;
                    // The range and rm_range overlap, distinguish the following.
                    // (a) The range is fully contained in the to be removed range.
                    //       rm |----------|
                    //       r    |----|
                    //  -> Remove range r.
                    // (b) The range overlaps on the left side with the to be removed range.
                    //       rm |----|
                    //       r    |----|
                    //  -> Adjust start of range r.
                    // (c) The range overlaps on the right side with the to be removed range.
                    //       rm      |---|
                    //       r    |----|
                    //  -> Adjust end of range r.
                    // (d) The to be removed range is enclosed by the range.
                    //       rm    |----|
                    //       r  |----------|
                    //  -> Split range r into two (create hole).
                    if (rm_range.contains(range.*)) {
                        try self.pop(idx);
                        continue :restart;
                    } else if (rm_range.start <= range.start) {
                        range.start = rm_range.end +| 1;
                    } else if (rm_range.end >= range.end) {
                        range.end = rm_range.start -| 1;
                    } else {
                        std.debug.assert(range.encloses(rm_range));
                        // Modify end only after pushing the new trailing range.
                        defer range.end = rm_range.start -| 1;
                        return try self.push(.{ .start = rm_range.end +| 1, .end = range.end });
                    }
                }
                break :restart;
            }
        }

        pub fn alloc(self: *@This(), size: u64, alignment: u64) ?u64 {
            if (size == 0 or !std.math.isPowerOfTwo(alignment))
                return null;

            for (self.ranges[0..self.used]) |range| {
                // Consume front padding until start is properly aligned.
                const start = std.mem.alignForward(u64, range.start, alignment);
                const end = (std.math.add(u64, start, size) catch return null) - 1;

                // Check if range can handle the allocation.
                if (end > range.end)
                    continue;

                // Remove range (including front padding). Range valid, ignore error.
                self.remove(.{ .start = range.start, .end = end }) catch unreachable;
                return start;
            }
            return null;
        }

        pub fn format(self: @This(), writer: *std.Io.Writer) std.Io.Writer.Error!void {
            for (self.ranges[0..self.used]) |r| {
                try writer.print("{x:08}-{x:08}\n", .{ r.start, r.end });
            }
        }
    };
}

test "Range" {
    const expect = std.testing.expect;
    const testee = Range{ .start = 0x10, .end = 0x20 };

    try expect(testee.overlaps(.{ .start = 0x10, .end = 0x10 }));
    try expect(testee.overlaps(.{ .start = 0x20, .end = 0x20 }));
    try expect(testee.overlaps(.{ .start = 0x0, .end = 0x18 }));
    try expect(testee.overlaps(.{ .start = 0x18, .end = 0x30 }));
    try expect(testee.overlaps(.{ .start = 0x0, .end = 0x30 }));

    try expect(testee.touches(.{ .start = 0x0, .end = 0xf }));
    try expect(testee.touches(.{ .start = 0x21, .end = 0x30 }));

    try expect(testee.contains(.{ .start = 0x11, .end = 0x11 }));
    try expect(testee.contains(.{ .start = 0x1f, .end = 0x1f }));
    try expect(testee.contains(.{ .start = 0x11, .end = 0x1f }));
    try expect(testee.contains(.{ .start = 0x10, .end = 0x10 }));
    try expect(testee.contains(.{ .start = 0x20, .end = 0x20 }));
    try expect(testee.contains(.{ .start = 0x10, .end = 0x20 }));
    try expect(!testee.contains(.{ .start = 0x0, .end = 0xf }));
    try expect(!testee.contains(.{ .start = 0x21, .end = 0x30 }));
    try expect(!testee.contains(.{ .start = 0x0, .end = 0x30 }));

    try expect(testee.encloses(.{ .start = 0x11, .end = 0x11 }));
    try expect(testee.encloses(.{ .start = 0x1f, .end = 0x1f }));
    try expect(testee.encloses(.{ .start = 0x11, .end = 0x1f }));
    try expect(!testee.encloses(.{ .start = 0x10, .end = 0x10 }));
    try expect(!testee.encloses(.{ .start = 0x20, .end = 0x20 }));
    try expect(!testee.encloses(.{ .start = 0x10, .end = 0x20 }));
    try expect(!testee.encloses(.{ .start = 0x0, .end = 0xf }));
    try expect(!testee.encloses(.{ .start = 0x21, .end = 0x30 }));
    try expect(!testee.encloses(.{ .start = 0x0, .end = 0x30 }));
}

test "RangeSet insert: duplicate is no-op" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x10, .end = 0x20 }, testee.ranges[0]);
}

test "RangeSet insert: touching left merges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x08, .end = 0x0f });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x08, .end = 0x20 }, testee.ranges[0]);
}

test "RangeSet insert: touching right merges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x21, .end = 0x28 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x10, .end = 0x28 }, testee.ranges[0]);
}

test "RangeSet insert: overlapping left merges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x08, .end = 0x15 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x08, .end = 0x20 }, testee.ranges[0]);
}

test "RangeSet insert: overlapping right merges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x18, .end = 0x28 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x10, .end = 0x28 }, testee.ranges[0]);
}

test "RangeSet insert: superset absorbs existing" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.insert(.{ .start = 0x00, .end = 0x100 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x00, .end = 0x100 }, testee.ranges[0]);
}

test "RangeSet insert: subset is absorbed" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0x100 });
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x00, .end = 0x100 }, testee.ranges[0]);
}

test "RangeSet insert: disjoint creates separate ranges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0x10 });
    try testee.insert(.{ .start = 0x20, .end = 0x30 });
    try testee.insert(.{ .start = 0x40, .end = 0x50 });
    try std.testing.expectEqual(@as(u8, 3), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x00, .end = 0x10 }, testee.ranges[0]);
    try std.testing.expectEqual(Range{ .start = 0x20, .end = 0x30 }, testee.ranges[1]);
    try std.testing.expectEqual(Range{ .start = 0x40, .end = 0x50 }, testee.ranges[2]);
}

test "RangeSet insert: bridging range merges multiple" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0x0f });
    try testee.insert(.{ .start = 0x20, .end = 0x2f });
    try std.testing.expectEqual(@as(u8, 2), testee.used);
    try testee.insert(.{ .start = 0x10, .end = 0x1f });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x00, .end = 0x2f }, testee.ranges[0]);
}

test "RangeSet insert: capacity exceeded returns error" {
    var testee = RangeSet(2).init;
    try testee.insert(.{ .start = 0x00, .end = 0x10 });
    try testee.insert(.{ .start = 0x20, .end = 0x30 });
    try std.testing.expectError(error.OutOfRanges, testee.insert(.{ .start = 0x40, .end = 0x50 }));
}

test "RangeSet remove: trim from left" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x30 });
    try testee.remove(.{ .start = 0x10, .end = 0x1f });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x20, .end = 0x30 }, testee.ranges[0]);
}

test "RangeSet remove: trim from right" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x30 });
    try testee.remove(.{ .start = 0x20, .end = 0x30 });
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x10, .end = 0x1f }, testee.ranges[0]);
}

test "RangeSet remove: fully contained splits range" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0xf0 });
    try testee.remove(.{ .start = 0x20, .end = 0x30 });
    try std.testing.expectEqual(@as(u8, 2), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x10, .end = 0x1f }, testee.ranges[0]);
    try std.testing.expectEqual(Range{ .start = 0x31, .end = 0xf0 }, testee.ranges[1]);
}

test "RangeSet remove: superset removes entire range" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x10, .end = 0x20 });
    try testee.remove(.{ .start = 0x00, .end = 0x30 });
    try std.testing.expectEqual(@as(u8, 0), testee.used);
}

test "RangeSet remove: spanning multiple ranges" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0x10 });
    try testee.insert(.{ .start = 0x20, .end = 0x30 });
    try testee.insert(.{ .start = 0x40, .end = 0x50 });
    try std.testing.expectEqual(@as(u8, 3), testee.used);
    try testee.remove(.{ .start = 0x15, .end = 0x45 });
    try std.testing.expectEqual(@as(u8, 2), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x00, .end = 0x10 }, testee.ranges[0]);
    try std.testing.expectEqual(Range{ .start = 0x46, .end = 0x50 }, testee.ranges[1]);
}

test "RangeSet alloc: invalid parameters" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0xff });
    try std.testing.expectEqual(null, testee.alloc(0, 4));
    try std.testing.expectEqual(null, testee.alloc(4, 3));
}

test "RangeSet alloc: sequential allocations" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x00, .end = 0x2f });
    try std.testing.expectEqual(@as(?u64, 0x00), testee.alloc(0x10, 8));
    try std.testing.expectEqual(@as(?u64, 0x10), testee.alloc(0x10, 8));
    try std.testing.expectEqual(@as(?u64, 0x20), testee.alloc(0x10, 8));
    try std.testing.expectEqual(@as(u8, 0), testee.used);
}

test "RangeSet alloc: alignment causes front padding" {
    var testee = RangeSet(4).init;
    try testee.insert(.{ .start = 0x01, .end = 0x10 });
    // Allocation aligns to 0x04, consumes bytes 0x04-0x07.
    // Front padding 0x01-0x03 is also removed.
    try std.testing.expectEqual(@as(?u64, 0x04), testee.alloc(4, 4));
    try std.testing.expectEqual(@as(u8, 1), testee.used);
    try std.testing.expectEqual(Range{ .start = 0x08, .end = 0x10 }, testee.ranges[0]);
}
