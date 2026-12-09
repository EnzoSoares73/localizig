const std = @import("std");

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
const TestKey = enum { greeting, farewell, @"home.title" };

const test_table: Table(TestLanguage, TestKey) = .init(.{
    .en = .init(.{ .greeting = "Hello", .farewell = "Goodbye", .@"home.title" = "Home" }),
    .@"pt-BR" = .init(.{ .greeting = "Olá", .farewell = null, .@"home.title" = "Início" }),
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
