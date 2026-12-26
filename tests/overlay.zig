const std = @import("std");
const db = @import("zigritedb");
const testing = std.testing;
const io = testing.io;
const support = @import("support/region.zig");
const key = support.key;
const put = support.put;
const batch = support.batch;

test "overlay reset stays on its opened directory and invalidates borrowed cache entries" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var base = try db.World.open(testing.allocator, io, tmp.dir, .{ .cache = .{ .bytes = 4096, .shards = 1 } });
    defer base.deinit();
    try testing.expectError(error.InvalidArgument, db.OverlayWorld.open(testing.allocator, io, &base, tmp.dir, "arena", .{ .region = .{ .cache = base.options.region.cache } }));
    var cache = try db.cache.Cache.init(testing.allocator, .{ .bytes = 4096, .shards = 1 });
    defer cache.deinit();
    var overlay = try db.OverlayWorld.open(testing.allocator, io, &base, tmp.dir, "arena", .{ .max_open_regions = 1, .region = .{ .cache = &cache } });
    defer overlay.deinit();
    var output: [16]u8 = undefined;
    try overlay.write(&.{put(0, "first")});
    try testing.expectEqualStrings("first", (try overlay.get(key(0), &output)).?);
    try tmp.dir.rename("arena", tmp.dir, "renamed", io);
    try tmp.dir.createDir(io, "arena", .default_dir);
    try tmp.dir.createDir(io, "arena/keep", .default_dir);
    try overlay.reset();
    try tmp.dir.access(io, "arena/keep", .{});
    try testing.expectEqual(null, try overlay.get(key(0), &output));
    try overlay.write(&.{put(0, "other")});
    try testing.expectEqualStrings("other", (try overlay.get(key(0), &output)).?);
    try overlay.write(&.{put(32, "next region")});
    try overlay.reset();
    try testing.expectEqual(null, try overlay.get(key(0), &output));
    try testing.expectEqual(null, try overlay.get(key(32), &output));
    try overlay.close();
    try testing.expectError(error.Closed, overlay.reset());
}

test "overlay reads fall through to the base, tombstones hide it and reset discards everything" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "template", .default_dir);
    const template = try tmp.dir.openDir(io, "template", .{});
    defer template.close(io);

    var base = try db.World.open(testing.allocator, io, template, .{});
    defer base.deinit();
    var big: [10000]u8 = undefined;
    @memset(&big, 'b');
    _ = try base.write(batch(1, &.{ put(0, "base0"), put(1, "base1"), put(2, "base2") }));

    var overlay = try db.OverlayWorld.open(testing.allocator, io, &base, tmp.dir, "arena", .{});
    defer overlay.deinit();
    {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
        overlay.allocator = failing.allocator();
        defer overlay.allocator = testing.allocator;
        var invalid = key(0);
        invalid.subchunk_y = 1;
        try testing.expectError(error.InvalidSubchunkY, overlay.write(&.{.put(invalid, "bad")}));
        try testing.expectError(error.EmptyBatch, overlay.write(&.{}));
        const original = overlay.overlay.options.region.batch_buffer_size;
        overlay.overlay.options.region.batch_buffer_size = 40;
        defer overlay.overlay.options.region.batch_buffer_size = original;
        try testing.expectError(error.BufferTooSmall, overlay.write(&.{put(0, "large")}));
    }
    var output: [16384]u8 = undefined;

    try overlay.write(&.{ put(0, "mine"), put(1, null), put(3, &big) });
    try overlay.write(&.{put(4, null)});

    try testing.expectEqualStrings("mine", (try overlay.get(key(0), &output)).?);
    try testing.expectEqual(null, try overlay.get(key(1), &output));
    try testing.expectEqualStrings("base2", (try overlay.get(key(2), &output)).?);
    try testing.expectEqualSlices(u8, &big, (try overlay.get(key(3), &output)).?);
    try testing.expectEqual(null, try overlay.get(key(5), &output));

    try testing.expectEqual(db.OverlayWorld.Lookup.deleted, try overlay.lookup(key(1), &output));
    try testing.expectEqual(db.OverlayWorld.Lookup.deleted, try overlay.lookup(key(4), &output));
    try testing.expectEqual(db.OverlayWorld.Lookup.absent, try overlay.lookup(key(2), &output));
    try testing.expectEqualStrings("mine", (try overlay.lookup(key(0), &output)).value);
    try testing.expectError(error.BufferTooSmall, overlay.get(key(3), output[0..10]));

    try overlay.reset();
    try testing.expectEqualStrings("base0", (try overlay.get(key(0), &output)).?);
    try testing.expectEqualStrings("base1", (try overlay.get(key(1), &output)).?);
    try testing.expectEqual(null, try overlay.get(key(3), &output));

    try overlay.write(&.{put(2, "again")});
    try testing.expectEqualStrings("again", (try overlay.get(key(2), &output)).?);
    try overlay.close();

    try testing.expectEqualStrings("base0", (try base.get(key(0), &output)).?);
    try testing.expectEqualStrings("base2", (try base.get(key(2), &output)).?);
    try base.close();
}
