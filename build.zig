const std = @import("std");

pub const TranslationsOptions = struct {
    source_dir: []const u8 = "localization",
    step_name: ?[]const u8 = "maketranslations",
    dependency_name: []const u8 = "localizig",
};

pub fn addTranslations(b: *std.Build, options: TranslationsOptions) *std.Build.Module {
    const dep = b.dependency(options.dependency_name, .{
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const generator = dep.artifact("maketranslations");

    const generate = b.addRunArtifact(generator);
    generate.addArg("--output");
    const output = generate.addOutputFileArg("translations.zig");
    generate.addDirectoryArg2(b.path(options.source_dir), .{});
    addTranslationInputs(b, generate, options.source_dir);

    if (options.step_name) |step_name| {
        const fill = b.addRunArtifact(generator);
        fill.setCwd(b.path("."));
        fill.has_side_effects = true;
        fill.addPassthruArgs();
        fill.addArg(options.source_dir);

        const step = b.step(step_name, "Add missing keys to the translation files (pass -- --check to only verify)");
        step.dependOn(&fill.step);
    }

    return b.createModule(.{
        .root_source_file = output,
        .imports = &.{.{ .name = "localizig", .module = dep.module("localizig") }},
    });
}

fn addTranslationInputs(b: *std.Build, run: *std.Build.Step.Run, source_dir: []const u8) void {
    b.dependOnDirectoryContents(b.path(source_dir));
    const io = b.graph.io;
    var dir = b.root.openDir(io, source_dir, .{ .iterate = true }) catch |err| {
        std.debug.panic("localizig: cannot open translations directory '{s}': {t}", .{ source_dir, err });
    };
    defer dir.close(io);

    var iterator = dir.iterate();
    while (iterator.next(io) catch |err| {
        std.debug.panic("localizig: cannot read translations directory '{s}': {t}", .{ source_dir, err });
    }) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.eql(u8, std.fs.path.extension(entry.name), ".zig")) continue;
        run.addFileInput(b.path(b.pathJoin(&.{ source_dir, entry.name })));
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const localizig = b.addModule("localizig", .{
        .root_source_file = b.path("src/localizig.zig"),
    });

    const maketranslations = b.addExecutable(.{
        .name = "maketranslations",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/maketranslations.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(maketranslations);

    const run_maketranslations = b.addRunArtifact(maketranslations);
    run_maketranslations.addPassthruArgs();
    const maketranslations_step = b.step("maketranslations", "Run the translations generator (pass arguments after --)");
    maketranslations_step.dependOn(&run_maketranslations.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const generate_fixture = b.addRunArtifact(maketranslations);
    generate_fixture.addArg("--output");
    const fixture_translations = generate_fixture.addOutputFileArg("translations.zig");
    generate_fixture.addDirectoryArg2(b.path("test/fixtures/localization"), .{});
    addTranslationInputs(b, generate_fixture, "test/fixtures/localization");

    const fixture_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/fixtures/translations_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{
                    .name = "translations",
                    .module = b.createModule(.{
                        .root_source_file = fixture_translations,
                        .imports = &.{.{ .name = "localizig", .module = localizig }},
                    }),
                },
            },
        }),
    });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(fixture_tests).step);
}
