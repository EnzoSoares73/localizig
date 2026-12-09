const std = @import("std");
const placeholder = @import("placeholder.zig");

/// The translations of every key in every language. `null` marks a missing translation.
pub fn Table(comptime Language: type, comptime Key: type) type {
    return std.EnumArray(Language, std.EnumArray(Key, ?[]const u8));
}

/// A translator bound at compile time to `table`. It is two words, never allocates and
/// needs no `deinit`, so it can be freely copied:
///
///     const l: Translator = .{ .language = .en };
///     l.t(.greeting);
///     l.in(.@"pt-BR").t(.greeting);
///     std.debug.print("{f}\n", .{l.fmt(.welcome, .{ .name = "Ana" })});
pub fn Translator(comptime Language: type, comptime Key: type, comptime table: *const Table(Language, Key)) type {
    if (@typeInfo(Language) != .@"enum") {
        @compileError("Translator expects Language to be an enum type, found " ++ @typeName(Language));
    }
    if (@typeInfo(Key) != .@"enum") {
        @compileError("Translator expects Key to be an enum type, found " ++ @typeName(Key));
    }

    return struct {
        const Self = @This();

        pub const Table = localizig.Table(Language, Key);

        /// A table with no translations, useful as a starting point for an overlay.
        pub const empty_table: Self.Table = .initFill(.initFill(null));

        /// The language used by `t` and `get`.
        language: Language,
        /// Optional caller-owned table checked before the generated one. Non-null entries
        /// take precedence; null entries fall through. The overlay and every string in it
        /// must outlive the translator, and changes made to it are seen immediately.
        overlay: ?*const Self.Table = null,

        /// Returns a copy of this translator that uses `language`.
        pub fn in(self: Self, language: Language) Self {
            var copy = self;
            copy.language = language;
            return copy;
        }

        /// Returns the translation of `key`, or null if it has none.
        pub fn get(self: Self, key: Key) ?[]const u8 {
            if (self.overlay) |overlay| {
                if (overlay.getPtrConst(self.language).get(key)) |value| return value;
            }
            return table.getPtrConst(self.language).get(key);
        }

        /// Returns the translation of `key`, or the key name if it has none.
        pub fn t(self: Self, key: Key) []const u8 {
            return self.get(key) orelse @tagName(key);
        }

        /// Returns a formatter that writes the translation of `key` with every `{name}`
        /// placeholder replaced by the field `name` of `args`. Print it with `{f}`:
        ///
        ///     std.debug.print("{f}\n", .{l.fmt(.welcome, .{ .name = "Ana", .count = 3 })});
        ///     const text = try std.fmt.allocPrint(gpa, "{f}", .{l.fmt(.welcome, args)});
        ///
        /// `args` must be a struct with exactly the placeholders used by `key` in any
        /// language; a missing or unknown field is a compile error. Strings are written as
        /// text, numbers in decimal, enums by tag name and types with a `format` method
        /// through it. Placeholders in overlay strings that have no matching field are
        /// written unchanged.
        pub fn fmt(self: Self, comptime key: Key, args: anytype) Formatted(key, @TypeOf(args)) {
            return .{ .translator = self, .args = args };
        }

        pub fn Formatted(comptime key: Key, comptime Args: type) type {
            checkArgs(key, Args);
            return struct {
                translator: Self,
                args: Args,

                pub fn format(f: @This(), writer: *std.Io.Writer) std.Io.Writer.Error!void {
                    try interpolate(writer, f.translator.t(key), f.args);
                }
            };
        }

        fn checkArgs(comptime key: Key, comptime Args: type) void {
            const info = @typeInfo(Args);
            // `.{}` is an empty tuple; accept it for keys without placeholders.
            if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len > 0)) {
                @compileError("fmt expects args to be a struct such as .{ .name = value }, found " ++ @typeName(Args));
            }
            const field_names = info.@"struct".field_names;
            @setEvalBranchQuota(10_000 + 1_000 * field_names.len * std.meta.tags(Language).len);
            const key_name = @tagName(key);
            for (std.meta.tags(Language)) |language| {
                const text = table.getPtrConst(language).get(key) orelse continue;
                var i: usize = 0;
                while (placeholder.next(text, i)) |p| : (i = p.end) {
                    if (!@hasField(Args, p.name)) {
                        @compileError("missing argument '" ++ p.name ++ "' for key '" ++ key_name ++ "' (used in " ++ @tagName(language) ++ ")");
                    }
                }
            }
            for (field_names) |field_name| {
                const used = for (std.meta.tags(Language)) |language| {
                    const text = table.getPtrConst(language).get(key) orelse continue;
                    if (placeholder.contains(text, field_name)) break true;
                } else false;
                if (!used) {
                    @compileError("key '" ++ key_name ++ "' has no placeholder '{" ++ field_name ++ "}' in any language");
                }
            }
        }

        /// Finds the language matching a tag such as `pt-BR`, `pt_br`, `pt_BR.UTF-8` or `pt`.
        /// Comparison ignores case and treats `_` as `-`. When there is no exact match, a
        /// language with the same primary subtag is returned, so `pt` and `pt-PT` both
        /// match `pt-BR` if that is the only Portuguese language.
        pub fn parseLanguage(tag: []const u8) ?Language {
            return localizig.parseLanguage(Language, tag);
        }
    };
}

const localizig = @This();

fn interpolate(writer: *std.Io.Writer, text: []const u8, args: anytype) std.Io.Writer.Error!void {
    const field_names = @typeInfo(@TypeOf(args)).@"struct".field_names;
    var i: usize = 0;
    while (placeholder.next(text, i)) |p| {
        try writer.writeAll(text[i..p.start]);
        i = p.end;
        inline for (field_names) |field_name| {
            if (std.mem.eql(u8, field_name, p.name)) {
                try writeArg(writer, @field(args, field_name));
                break;
            }
        } else try writer.writeAll(text[p.start..p.end]);
    }
    try writer.writeAll(text[i..]);
}

fn writeArg(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (comptime isString(T)) return writer.writeAll(value);
    switch (@typeInfo(T)) {
        .int, .comptime_int, .float, .comptime_float => return writer.print("{d}", .{value}),
        .@"struct", .@"union", .@"enum", .@"opaque" => if (comptime std.meta.hasMethod(T, "format")) {
            return writer.print("{f}", .{value});
        },
        else => {},
    }
    switch (@typeInfo(T)) {
        .@"enum" => return writer.writeAll(@tagName(value)),
        .enum_literal => return writer.writeAll(@tagName(value)),
        .bool => return writer.writeAll(if (value) "true" else "false"),
        else => return writer.print("{any}", .{value}),
    }
}

fn isString(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer) return false;
    const pointer = info.pointer;
    return switch (pointer.size) {
        .slice => pointer.child == u8,
        .one => switch (@typeInfo(pointer.child)) {
            .array => |array| array.child == u8,
            else => false,
        },
        else => false,
    };
}

fn parseLanguage(comptime Language: type, raw: []const u8) ?Language {
    const end = std.mem.indexOfAny(u8, raw, ".@") orelse raw.len;
    const tag = raw[0..end];
    if (tag.len == 0) return null;

    const languages = std.meta.tags(Language);
    for (languages) |language| {
        if (tagEql(@tagName(language), tag)) return language;
    }
    const primary = primarySubtag(tag);
    for (languages) |language| {
        if (tagEql(@tagName(language), primary)) return language;
    }
    for (languages) |language| {
        if (tagEql(primarySubtag(@tagName(language)), primary)) return language;
    }
    return null;
}

fn primarySubtag(tag: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, tag, "-_") orelse tag.len;
    return tag[0..end];
}

fn tagEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (normalize(x) != normalize(y)) return false;
    }
    return true;
}

fn normalize(c: u8) u8 {
    return if (c == '_') '-' else std.ascii.toLower(c);
}

const testing = std.testing;

const TestLanguage = enum { en, @"pt-BR", es };
const TestKey = enum { greeting, farewell, @"home.title", welcome, items };

const test_table: Table(TestLanguage, TestKey) = .init(.{
    .en = .init(.{ .greeting = "Hello", .farewell = "Goodbye", .@"home.title" = "Home", .welcome = "Welcome, {name}!", .items = "{count} items in {place}" }),
    .@"pt-BR" = .init(.{ .greeting = "Olá", .farewell = null, .@"home.title" = "Início", .welcome = "Bem-vindo, {name}!", .items = "{count} itens" }),
    .es = .initFill(null),
});

const TestTranslator = Translator(TestLanguage, TestKey, &test_table);

test "t returns the translation for the translator's language" {
    const en: TestTranslator = .{ .language = .en };
    const pt: TestTranslator = .{ .language = .@"pt-BR" };

    try testing.expectEqualStrings("Hello", en.t(.greeting));
    try testing.expectEqualStrings("Olá", pt.t(.greeting));
    try testing.expectEqualStrings("Início", pt.t(.@"home.title"));
}

test "in switches language without changing the original" {
    const l: TestTranslator = .{ .language = .en };

    try testing.expectEqualStrings("Olá", l.in(.@"pt-BR").t(.greeting));
    try testing.expectEqualStrings("Hello", l.t(.greeting));
}

test "t falls back to the key name when the translation is missing" {
    const l: TestTranslator = .{ .language = .@"pt-BR" };

    try testing.expectEqualStrings("farewell", l.t(.farewell));
    try testing.expectEqualStrings("greeting", l.in(.es).t(.greeting));
}

test "get returns null when the translation is missing" {
    const l: TestTranslator = .{ .language = .en };

    try testing.expectEqualStrings("Hello", l.get(.greeting).?);
    try testing.expectEqual(null, l.in(.@"pt-BR").get(.farewell));
    try testing.expectEqual(null, l.in(.es).get(.greeting));
}

test "overlay takes precedence over the table" {
    var overlay = TestTranslator.empty_table;
    overlay.getPtr(.en).set(.greeting, "Hi");
    overlay.getPtr(.@"pt-BR").set(.farewell, "Tchau");

    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Hi", l.t(.greeting));
    try testing.expectEqualStrings("Tchau", l.in(.@"pt-BR").t(.farewell));
    try testing.expectEqualStrings("Hello", test_table.get(.en).get(.greeting).?);
}

test "null overlay entries fall through to the table" {
    var overlay = TestTranslator.empty_table;
    overlay.getPtr(.en).set(.greeting, "Hi");

    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Goodbye", l.t(.farewell));
    try testing.expectEqualStrings("greeting", l.in(.es).t(.greeting));
}

test "overlay changes are visible without reinitializing" {
    var overlay = TestTranslator.empty_table;
    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Hello", l.t(.greeting));
    overlay.getPtr(.en).set(.greeting, "Hey");
    try testing.expectEqualStrings("Hey", l.t(.greeting));
}

test "parseLanguage matches exact tags ignoring case and separator" {
    try testing.expectEqual(.en, TestTranslator.parseLanguage("en"));
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("pt-BR"));
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("pt_br"));
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("PT-BR"));
}

test "parseLanguage strips POSIX encoding and modifier" {
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("pt_BR.UTF-8"));
    try testing.expectEqual(.en, TestTranslator.parseLanguage("en_US.UTF-8@euro"));
}

test "parseLanguage falls back to the primary subtag" {
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("pt"));
    try testing.expectEqual(.@"pt-BR", TestTranslator.parseLanguage("pt-PT"));
    try testing.expectEqual(.en, TestTranslator.parseLanguage("en-GB"));
    try testing.expectEqual(.es, TestTranslator.parseLanguage("es-419"));
}

test "parseLanguage returns null for unknown tags" {
    try testing.expectEqual(null, TestTranslator.parseLanguage("fr"));
    try testing.expectEqual(null, TestTranslator.parseLanguage(""));
    try testing.expectEqual(null, TestTranslator.parseLanguage("C.UTF-8"));
}

fn expectFmt(expected: []const u8, formatted: anytype) !void {
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings(expected, try std.fmt.bufPrint(&buffer, "{f}", .{formatted}));
}

test "fmt replaces placeholders with arguments" {
    const l: TestTranslator = .{ .language = .en };

    try expectFmt("Welcome, Ana!", l.fmt(.welcome, .{ .name = "Ana" }));
    try expectFmt("Bem-vindo, Ana!", l.in(.@"pt-BR").fmt(.welcome, .{ .name = "Ana" }));
    try expectFmt("3 items in the cart", l.fmt(.items, .{ .count = 3, .place = "the cart" }));
}

test "fmt accepts arguments only some languages use" {
    const l: TestTranslator = .{ .language = .@"pt-BR" };

    try expectFmt("3 itens", l.fmt(.items, .{ .count = 3, .place = "o carrinho" }));
}

test "fmt formats numbers, enums, bools and runtime strings" {
    const l: TestTranslator = .{ .language = .en };
    var name_buffer = "Bob".*;
    const name: []const u8 = &name_buffer;

    try expectFmt("Welcome, Bob!", l.fmt(.welcome, .{ .name = name }));
    try expectFmt("Welcome, 1.5!", l.fmt(.welcome, .{ .name = @as(f32, 1.5) }));
    try expectFmt("Welcome, en!", l.fmt(.welcome, .{ .name = TestLanguage.en }));
    try expectFmt("Welcome, true!", l.fmt(.welcome, .{ .name = true }));
}

test "fmt uses the format method of arguments" {
    const Point = struct {
        x: i32,
        y: i32,
        pub fn format(p: @This(), writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.print("({d}, {d})", .{ p.x, p.y });
        }
    };
    const l: TestTranslator = .{ .language = .en };

    try expectFmt("Welcome, (1, 2)!", l.fmt(.welcome, .{ .name = Point{ .x = 1, .y = 2 } }));
}

test "fmt without placeholders and for missing translations" {
    const l: TestTranslator = .{ .language = .es };

    try expectFmt("greeting", l.fmt(.greeting, .{}));
    try expectFmt("welcome", l.fmt(.welcome, .{ .name = "Ana" }));
}

test "fmt leaves unknown placeholders and other braces in overlays unchanged" {
    var overlay = TestTranslator.empty_table;
    overlay.getPtr(.en).set(.welcome, "{greeting} {name}, {} {1} { name }");
    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try expectFmt("{greeting} Ana, {} {1} { name }", l.fmt(.welcome, .{ .name = "Ana" }));
}

test "fmt works with allocPrint" {
    const l: TestTranslator = .{ .language = .en };
    const text = try std.fmt.allocPrint(testing.allocator, "{f}", .{l.fmt(.welcome, .{ .name = "Ana" })});
    defer testing.allocator.free(text);

    try testing.expectEqualStrings("Welcome, Ana!", text);
}
