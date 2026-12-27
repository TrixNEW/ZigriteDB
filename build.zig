const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const module = b.addModule("zigritedb", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const library = b.addLibrary(.{
        .name = "zigritedb",
        .linkage = .static,
        .root_module = module,
    });
    b.installArtifact(library);

    const native_module = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .link_libc = true,
        .target = target,
        .optimize = optimize,
    });
    const native = b.addLibrary(.{
        .name = "zigritedb_native",
        .linkage = .dynamic,
        .root_module = native_module,
        .version = .{ .major = 3, .minor = 4, .patch = 0 },
    });
    b.installArtifact(native);
    b.installFile("include/zigritedb.h", "include/zigritedb.h");

    const smoke_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    smoke_module.addCSourceFile(.{ .file = b.path("tests/native/native_smoke.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    smoke_module.addIncludePath(b.path("include"));
    smoke_module.linkLibrary(native);
    const smoke = b.addExecutable(.{ .name = "native_smoke", .root_module = smoke_module });
    const native_tests = b.step("native-test", "Build the C API smoke test");
    native_tests.dependOn(&b.addInstallArtifact(smoke, .{}).step);
    native_tests.dependOn(&b.addInstallArtifact(native, .{}).step);

    const soak_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    soak_module.addCSourceFile(.{ .file = b.path("tests/native/native_soak.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    soak_module.addIncludePath(b.path("include"));
    soak_module.linkLibrary(native);
    soak_module.linkSystemLibrary("pthread", .{});
    const soak = b.addExecutable(.{ .name = "native_soak", .root_module = soak_module });
    const soak_tests = b.step("native-soak", "Build the Linux C API model soak");
    soak_tests.dependOn(&b.addInstallArtifact(soak, .{}).step);
    soak_tests.dependOn(&b.addInstallArtifact(native, .{}).step);

    const tool_module = b.createModule(.{
        .root_source_file = b.path("src/tool/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zigritedb", .module = module }},
    });
    const tool = b.addExecutable(.{ .name = "zigrite", .root_module = tool_module });
    b.installArtifact(tool);

    const micro_module = b.createModule(.{
        .root_source_file = b.path("tests/bench/micro.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zigritedb", .module = module }},
    });
    const micro = b.addRunArtifact(b.addExecutable(.{ .name = "micro", .root_module = micro_module }));
    micro.addPassthruArgs();
    b.step("micro", "Run component micro-benchmarks").dependOn(&micro.step);

    const filters: []const []const u8 = if (b.option([]const u8, "test-filter", "Run tests whose names contain this text")) |filter| &.{filter} else &.{};
    const unit_tests = b.addTest(.{ .root_module = module, .filters = filters });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zigritedb", .module = module }},
    });
    const integration_tests = b.addTest(.{ .root_module = integration_module, .filters = filters });
    const run_integration_tests = b.addRunArtifact(integration_tests);

    const fuzz_module = b.createModule(.{
        .root_source_file = b.path("tests/fuzz.zig"),
        .error_tracing = false,
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zigritedb", .module = module }},
    });
    const fuzz_tests = b.addTest(.{ .root_module = fuzz_module, .use_llvm = true, .use_lld = true });
    b.step("fuzz", "Run the parser fuzz target").dependOn(&b.addRunArtifact(fuzz_tests).step);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_unit_tests.step);
    b.step("unit-test", "Run unit tests").dependOn(&run_unit_tests.step);
    test_step.dependOn(&run_integration_tests.step);
}
