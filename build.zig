const std = @import("std");

pub const MakeTranslationsOptions = struct {
    dependency_name: []const u8 = "localizig",
    source_dir: []const u8 = "localization",
    output: []const u8 = "src/translations.zig",
};

pub fn addMakeTranslations(b: *std.Build, options: MakeTranslationsOptions) *std.Build.Step {
    const dep = b.dependency(options.dependency_name, .{
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });

    const run = b.addRunArtifact(dep.artifact("maketranslations"));
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    run.addPassthruArgs();
    run.addArgs(&.{ options.source_dir, options.output });

    const step = b.step("maketranslations", "Generate translations from localization files and add missing keys (pass -- --check to only verify)");
    step.dependOn(&run.step);
    return step;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const localizig = b.addModule("localizig", .{
        .root_source_file = b.path("src/Localizig.zig"),
        .target = target,
        .optimize = optimize,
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
    const maketranslations_step = b.step("maketranslations", "Generate translations.zig from localization files");
    maketranslations_step.dependOn(&run_maketranslations.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const generate_fixture = b.addRunArtifact(maketranslations);
    generate_fixture.addDirectoryArg(b.path("test/fixtures/localization"));
    const fixture_translations = generate_fixture.addOutputFileArg("translations.zig");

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
