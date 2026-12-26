const std = @import("std");

const Entry = @import("../batch/write.zig").Entry;
const Key = @import("../format/key.zig").Key;
const world_module = @import("world.zig");
const World = world_module.World;

pub const OverlayWorld = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    base: *World,
    options: world_module.Options,
    overlay: World,

    pub const Lookup = union(enum) {
        absent,
        deleted,
        value: []const u8,
    };

    const tombstone = 0;
    const present = 1;
    const inline_len = 8192;

    pub fn open(allocator: std.mem.Allocator, io: std.Io, base: *World, parent: std.Io.Dir, name: []const u8, options: world_module.Options) !OverlayWorld {
        if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or std.mem.findScalar(u8, name, '/') != null) return error.InvalidArgument;
        parent.createDir(io, name, .default_dir) catch |err| if (err != error.PathAlreadyExists) return err;
        const dir = try parent.openDir(io, name, .{ .follow_symlinks = false });
        defer dir.close(io);
        return .{
            .allocator = allocator,
            .io = io,
            .base = base,
            .options = options,
            .overlay = try World.open(allocator, io, dir, options),
        };
    }

    pub fn close(self: *OverlayWorld) !void {
        try self.overlay.close();
    }

    pub fn deinit(self: *OverlayWorld) void {
        self.overlay.deinit();
    }

    /// Requires exclusive access. Keep the original directory even if its name has been reused.
    pub fn reset(self: *OverlayWorld) !void {
        if (self.overlay.closed) return error.Closed;
        const dir = try self.overlay.directory.dir.openDir(self.io, ".", .{});
        defer dir.close(self.io);
        try self.overlay.close();
        self.overlay = try World.open(self.allocator, self.io, dir, self.options);
        errdefer self.overlay.deinit();
        if (self.options.cache.bytes == 0) {
            if (self.options.region.cache) |cache| cache.clear();
        }
        const regions = try self.overlay.regions(self.allocator);
        defer self.allocator.free(regions);
        var buffer: [40]u8 = undefined;
        for (regions) |region| try dir.deleteTree(self.io, World.regionName(&buffer, region));
        try self.overlay.directory.syncEntries();
    }

    pub fn lookup(self: *OverlayWorld, key: Key, output: []u8) !Lookup {
        var stack: [inline_len]u8 = undefined;
        var heap: []u8 = &.{};
        defer self.allocator.free(heap);
        var buffer: []u8 = &stack;
        const found: ?[]const u8 = while (true) {
            var required: usize = 0;
            break self.overlay.getSized(key, buffer, &required) catch |err| {
                if (err != error.BufferTooSmall) return err;
                self.allocator.free(heap);
                heap = &.{};
                heap = try self.allocator.alloc(u8, required);
                buffer = heap;
                continue;
            };
        };
        const record = found orelse return .absent;

        if (record.len == 0) return error.InvalidOverlayRecord;
        return switch (record[0]) {
            tombstone => if (record.len == 1) .deleted else error.InvalidOverlayRecord,
            present => {
                const value = record[1..];
                if (output.len < value.len) return error.BufferTooSmall;
                @memcpy(output[0..value.len], value);
                return .{ .value = output[0..value.len] };
            },
            else => error.InvalidOverlayRecord,
        };
    }

    pub fn get(self: *OverlayWorld, key: Key, output: []u8) !?[]const u8 {
        return switch (try self.lookup(key, output)) {
            .absent => self.base.get(key, output),
            .deleted => null,
            .value => |value| value,
        };
    }

    pub fn write(self: *OverlayWorld, entries: []const Entry) !void {
        const size = try (@import("../batch/write.zig").WriteBatch{ .entries = entries }).validate();
        if (size + entries.len > self.overlay.options.region.batch_buffer_size) return error.BufferTooSmall;
        var total: usize = 0;
        for (entries) |item| total += (if (item.value) |value| value.len else 0) + 1;

        const values = try self.allocator.alloc(u8, total);
        defer self.allocator.free(values);
        const marked = try self.allocator.alloc(Entry, entries.len);
        defer self.allocator.free(marked);

        var offset: usize = 0;
        for (entries, marked) |item, *out| {
            const value = item.value orelse &.{};
            const bytes = values[offset..][0 .. value.len + 1];
            bytes[0] = if (item.value == null) tombstone else present;
            @memcpy(bytes[1..], value);
            offset += bytes.len;
            out.* = .{ .key = item.key, .value = bytes };
        }
        _ = try self.overlay.write(.{ .entries = marked });
    }
};
