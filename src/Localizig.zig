const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn Localizig(comptime Language: type, comptime Key: type) type {
    if (@typeInfo(Language) != .@"enum") {
        @compileError("Localizig expects Language to be an enum type, found " ++ @typeName(Language));
    }
    if (@typeInfo(Key) != .@"enum") {
        @compileError("Localizig expects Key to be an enum type, found " ++ @typeName(Key));
    }

    return struct {
        const Self = @This();

        pub const Translations = std.EnumArray(Key, ?[]const u8);
        pub const Table = std.EnumArray(Language, Translations);

        allocator: Allocator,
        default_language: Language,
        static: ?*const Table,
        languages: Table,

        pub const Options = struct {
            language: ?Language = null,
        };

        pub fn init(allocator: Allocator, default_language: Language) Self {
            return .{
                .allocator = allocator,
                .default_language = default_language,
                .static = null,
                .languages = .initFill(.initFill(null)),
            };
        }

        pub fn initStatic(allocator: Allocator, default_language: Language, table: *const Table) Self {
            return .{
                .allocator = allocator,
                .default_language = default_language,
                .static = table,
                .languages = .initFill(.initFill(null)),
            };
        }

        pub fn deinit(self: *Self) void {
            for (&self.languages.values) |*translations| {
                for (translations.values) |value| {
                    if (value) |v| self.allocator.free(v);
                }
            }
            self.* = undefined;
        }

        pub fn put(self: *Self, language: Language, key: Key, value: []const u8) Allocator.Error!void {
            const owned_value = try self.allocator.dupe(u8, value);
            const slot = self.languages.getPtr(language).getPtr(key);
            if (slot.*) |old| self.allocator.free(old);
            slot.* = owned_value;
        }

        pub fn get(self: *const Self, key: Key, language: Language) ?[]const u8 {
            if (self.languages.getPtrConst(language).get(key)) |value| return value;
            const table = self.static orelse return null;
            return table.getPtrConst(language).get(key);
        }

        pub fn t(self: *const Self, key: Key, options: Options) []const u8 {
            const language = options.language orelse self.default_language;
            return self.get(key, language) orelse @tagName(key);
        }
    };
}

const testing = std.testing;

const TestLanguage = enum { en, @"pt-BR", es };
const TestKey = enum { greeting, farewell, @"home.title" };
const TestLocalizig = Localizig(TestLanguage, TestKey);

test "t returns the translation for the requested language" {
    var l = TestLocalizig.init(testing.allocator, .en);
    defer l.deinit();

    try l.put(.en, .greeting, "Hello");
    try l.put(.@"pt-BR", .greeting, "Olá");

    try testing.expectEqualStrings("Hello", l.t(.greeting, .{ .language = .en }));
    try testing.expectEqualStrings("Olá", l.t(.greeting, .{ .language = .@"pt-BR" }));
}

test "t uses the default language when none is given" {
    var l = TestLocalizig.init(testing.allocator, .@"pt-BR");
    defer l.deinit();

    try l.put(.en, .greeting, "Hello");
    try l.put(.@"pt-BR", .greeting, "Olá");

    try testing.expectEqualStrings("Olá", l.t(.greeting, .{}));
}

test "t falls back to the key name when the translation is missing" {
    var l = TestLocalizig.init(testing.allocator, .en);
    defer l.deinit();

    try l.put(.en, .greeting, "Hello");

    try testing.expectEqualStrings("farewell", l.t(.farewell, .{}));
    try testing.expectEqualStrings("greeting", l.t(.greeting, .{ .language = .es }));
    try testing.expectEqualStrings("home.title", l.t(.@"home.title", .{}));
}

test "get returns null when the translation is missing" {
    var l = TestLocalizig.init(testing.allocator, .en);
    defer l.deinit();

    try l.put(.en, .greeting, "Hello");

    try testing.expectEqualStrings("Hello", l.get(.greeting, .en).?);
    try testing.expectEqual(null, l.get(.farewell, .en));
    try testing.expectEqual(null, l.get(.greeting, .es));
}

test "put replaces an existing translation" {
    var l = TestLocalizig.init(testing.allocator, .en);
    defer l.deinit();

    try l.put(.en, .greeting, "Hello");
    try l.put(.en, .greeting, "Hi");

    try testing.expectEqualStrings("Hi", l.t(.greeting, .{}));
}

test "put copies the value" {
    var l = TestLocalizig.init(testing.allocator, .en);
    defer l.deinit();

    var value = "Hello".*;
    try l.put(.en, .greeting, &value);

    @memset(&value, 'x');

    try testing.expectEqualStrings("Hello", l.t(.greeting, .{}));
}

const test_table: TestLocalizig.Table = .init(.{
    .en = .init(.{ .greeting = "Hello", .farewell = "Goodbye", .@"home.title" = "Home" }),
    .@"pt-BR" = .init(.{ .greeting = "Olá", .farewell = null, .@"home.title" = "Início" }),
    .es = .initFill(null),
});

test "initStatic reads translations from the table" {
    var l = TestLocalizig.initStatic(testing.allocator, .en, &test_table);
    defer l.deinit();

    try testing.expectEqualStrings("Hello", l.t(.greeting, .{}));
    try testing.expectEqualStrings("Início", l.t(.@"home.title", .{ .language = .@"pt-BR" }));
    try testing.expectEqualStrings("Olá", l.get(.greeting, .@"pt-BR").?);
}

test "initStatic falls back to the key name for null entries" {
    var l = TestLocalizig.initStatic(testing.allocator, .@"pt-BR", &test_table);
    defer l.deinit();

    try testing.expectEqual(null, l.get(.farewell, .@"pt-BR"));
    try testing.expectEqualStrings("farewell", l.t(.farewell, .{}));
    try testing.expectEqualStrings("greeting", l.t(.greeting, .{ .language = .es }));
}

test "put overrides the static table" {
    var l = TestLocalizig.initStatic(testing.allocator, .en, &test_table);
    defer l.deinit();

    try l.put(.en, .greeting, "Hi");
    try l.put(.@"pt-BR", .farewell, "Tchau");

    try testing.expectEqualStrings("Hi", l.t(.greeting, .{}));
    try testing.expectEqualStrings("Tchau", l.t(.farewell, .{ .language = .@"pt-BR" }));
    try testing.expectEqualStrings("Hello", test_table.get(.en).get(.greeting).?);
}

test "initStatic does not leak when allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var l = TestLocalizig.initStatic(allocator, .en, &test_table);
            defer l.deinit();

            try l.put(.en, .greeting, "Hi");
            try l.put(.es, .farewell, "Adiós");
        }
    }.run, .{});
}

test "put does not leak when allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var l = TestLocalizig.init(allocator, .en);
            defer l.deinit();

            try l.put(.en, .greeting, "Hello");
            try l.put(.en, .greeting, "Hi");
            try l.put(.@"pt-BR", .greeting, "Olá");
        }
    }.run, .{});
}
