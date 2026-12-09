const std = @import("std");
const placeholder = @import("placeholder.zig");

pub const plural = @import("plural.zig");

pub const Message = struct {
    zero: ?[]const u8 = null,
    one: ?[]const u8 = null,
    two: ?[]const u8 = null,
    few: ?[]const u8 = null,
    many: ?[]const u8 = null,
    other: []const u8,

    pub fn text(value: []const u8) Message {
        return .{ .other = value };
    }

    pub fn form(message: Message, category: plural.Category) []const u8 {
        return switch (category) {
            .other => message.other,
            inline else => |c| @field(message, @tagName(c)) orelse message.other,
        };
    }

    pub fn isPlural(message: Message) bool {
        return message.zero != null or message.one != null or message.two != null or
            message.few != null or message.many != null;
    }
};

pub fn Table(comptime Language: type, comptime Key: type) type {
    return std.EnumArray(Language, std.EnumArray(Key, ?Message));
}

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

        pub const plural_rules: std.EnumArray(Language, plural.Rule) = blk: {
            @setEvalBranchQuota(100_000 * std.meta.tags(Language).len);
            var rules: std.EnumArray(Language, plural.Rule) = undefined;
            for (std.meta.tags(Language)) |language| {
                rules.set(language, plural.ruleFor(@tagName(language)) orelse .other);
            }
            break :blk rules;
        };

        pub const Overlay = struct {
            messages: Self.Table = .initFill(.initFill(null)),

            pub const empty: Overlay = .{};

            pub fn set(overlay: *Overlay, language: Language, key: Key, value: []const u8) void {
                overlay.messages.getPtr(language).set(key, .text(value));
            }

            pub fn setPlural(overlay: *Overlay, language: Language, key: Key, value: Message) void {
                overlay.messages.getPtr(language).set(key, value);
            }

            pub fn remove(overlay: *Overlay, language: Language, key: Key) void {
                overlay.messages.getPtr(language).set(key, null);
            }

            pub fn get(overlay: *const Overlay, language: Language, key: Key) ?Message {
                return overlay.messages.getPtrConst(language).get(key);
            }
        };

        language: Language,
        overlay: ?*const Overlay = null,

        pub fn in(self: Self, language: Language) Self {
            var copy = self;
            copy.language = language;
            return copy;
        }

        pub fn message(self: Self, key: Key) ?Message {
            if (self.overlay) |overlay| {
                if (overlay.get(self.language, key)) |value| return value;
            }
            return table.getPtrConst(self.language).get(key);
        }

        pub fn get(self: Self, key: Key) ?[]const u8 {
            const value = self.message(key) orelse return null;
            return value.other;
        }

        pub fn t(self: Self, key: Key) []const u8 {
            return self.get(key) orelse @tagName(key);
        }

        pub fn pluralCategory(self: Self, count: u64) plural.Category {
            return plural_rules.get(self.language).category(count);
        }

        pub fn fmt(self: Self, comptime key: Key, args: anytype) Formatted(key, @TypeOf(args)) {
            return .{ .translator = self, .args = args };
        }

        pub fn Formatted(comptime key: Key, comptime Args: type) type {
            checkArgs(key, Args);
            return struct {
                translator: Self,
                args: Args,

                pub fn format(f: @This(), writer: *std.Io.Writer) std.Io.Writer.Error!void {
                    const value = f.translator.message(key) orelse return writer.writeAll(@tagName(key));
                    const category: plural.Category = if (@hasField(Args, "count"))
                        f.translator.pluralCategory(pluralCount(f.args.count))
                    else
                        .other;
                    try interpolate(writer, value.form(category), f.args);
                }
            };
        }

        fn isPluralKey(comptime key: Key) bool {
            for (std.meta.tags(Language)) |language| {
                const value = table.getPtrConst(language).get(key) orelse continue;
                if (value.isPlural()) return true;
            }
            return false;
        }

        fn usesPlaceholder(comptime key: Key, comptime name: []const u8) bool {
            for (std.meta.tags(Language)) |language| {
                const value = table.getPtrConst(language).get(key) orelse continue;
                for (std.enums.values(plural.Category)) |category| {
                    if (placeholder.contains(value.form(category), name)) return true;
                }
            }
            return false;
        }

        fn checkArgs(comptime key: Key, comptime Args: type) void {
            const info = @typeInfo(Args);
            if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len > 0)) {
                @compileError("fmt expects args to be a struct such as .{ .name = value }, found " ++ @typeName(Args));
            }
            const field_names = info.@"struct".field_names;
            @setEvalBranchQuota(20_000 + 5_000 * (field_names.len + 1) * std.meta.tags(Language).len);
            const key_name = @tagName(key);
            const is_plural = isPluralKey(key);

            if (is_plural and !@hasField(Args, "count")) {
                @compileError("key '" ++ key_name ++ "' has plural forms, so fmt needs a 'count' argument");
            }
            if (@hasField(Args, "count") and is_plural) {
                switch (@typeInfo(@FieldType(Args, "count"))) {
                    .int, .comptime_int => {},
                    else => @compileError("'count' must be an integer to select a plural form of key '" ++ key_name ++ "', found " ++ @typeName(@FieldType(Args, "count"))),
                }
            }
            for (std.meta.tags(Language)) |language| {
                const value = table.getPtrConst(language).get(key) orelse continue;
                for (std.enums.values(plural.Category)) |category| {
                    const text = value.form(category);
                    var i: usize = 0;
                    while (placeholder.next(text, i)) |p| : (i = p.end) {
                        if (!@hasField(Args, p.name)) {
                            @compileError("missing argument '" ++ p.name ++ "' for key '" ++ key_name ++ "' (used in " ++ @tagName(language) ++ ")");
                        }
                    }
                }
            }
            for (field_names) |field_name| {
                if (is_plural and std.mem.eql(u8, field_name, "count")) continue;
                if (!usesPlaceholder(key, field_name)) {
                    @compileError("key '" ++ key_name ++ "' has no placeholder '{" ++ field_name ++ "}' in any language");
                }
            }
        }

        pub fn parseLanguage(tag: []const u8) ?Language {
            return localizig.parseLanguage(Language, tag);
        }
    };
}

const localizig = @This();

fn pluralCount(count: anytype) u64 {
    return switch (@typeInfo(@TypeOf(count))) {
        .comptime_int => @abs(count),
        .int => std.math.cast(u64, @abs(count)) orelse std.math.maxInt(u64),
        else => @compileError("count must be an integer, found " ++ @typeName(@TypeOf(count))),
    };
}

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
const TestKey = enum { greeting, farewell, @"home.title", welcome, items, messages };

const test_table: Table(TestLanguage, TestKey) = .init(.{
    .en = .init(.{
        .greeting = .text("Hello"),
        .farewell = .text("Goodbye"),
        .@"home.title" = .text("Home"),
        .welcome = .text("Welcome, {name}!"),
        .items = .text("{count} items in {place}"),
        .messages = .{ .one = "{name}, you have one message.", .other = "{name}, you have {count} messages." },
    }),
    .@"pt-BR" = .init(.{
        .greeting = .text("Olá"),
        .farewell = null,
        .@"home.title" = .text("Início"),
        .welcome = .text("Bem-vindo, {name}!"),
        .items = .text("{count} itens"),
        .messages = .{ .one = "{name}, você tem {count} mensagem.", .other = "{name}, você tem {count} mensagens." },
    }),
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
    var overlay: TestTranslator.Overlay = .empty;
    overlay.set(.en, .greeting, "Hi");
    overlay.set(.@"pt-BR", .farewell, "Tchau");

    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Hi", l.t(.greeting));
    try testing.expectEqualStrings("Tchau", l.in(.@"pt-BR").t(.farewell));
    try testing.expectEqualStrings("Hello", test_table.get(.en).get(.greeting).?.other);
}

test "null overlay entries fall through to the table" {
    var overlay: TestTranslator.Overlay = .empty;
    overlay.set(.en, .greeting, "Hi");

    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Goodbye", l.t(.farewell));
    try testing.expectEqualStrings("greeting", l.in(.es).t(.greeting));
}

test "overlay changes are visible without reinitializing" {
    var overlay: TestTranslator.Overlay = .empty;
    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try testing.expectEqualStrings("Hello", l.t(.greeting));
    overlay.set(.en, .greeting, "Hey");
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
    var overlay: TestTranslator.Overlay = .empty;
    overlay.set(.en, .welcome, "{greeting} {name}, {} {1} { name }");
    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try expectFmt("{greeting} Ana, {} {1} { name }", l.fmt(.welcome, .{ .name = "Ana" }));
}

test "fmt works with allocPrint" {
    const l: TestTranslator = .{ .language = .en };
    const text = try std.fmt.allocPrint(testing.allocator, "{f}", .{l.fmt(.welcome, .{ .name = "Ana" })});
    defer testing.allocator.free(text);

    try testing.expectEqualStrings("Welcome, Ana!", text);
}

test "fmt selects the plural form from count" {
    const en: TestTranslator = .{ .language = .en };
    const pt = en.in(.@"pt-BR");

    try expectFmt("Ana, you have one message.", en.fmt(.messages, .{ .name = "Ana", .count = 1 }));
    try expectFmt("Ana, you have 0 messages.", en.fmt(.messages, .{ .name = "Ana", .count = 0 }));
    try expectFmt("Ana, you have 2 messages.", en.fmt(.messages, .{ .name = "Ana", .count = 2 }));
    try expectFmt("Ana, você tem 0 mensagem.", pt.fmt(.messages, .{ .name = "Ana", .count = 0 }));
    try expectFmt("Ana, você tem 1 mensagem.", pt.fmt(.messages, .{ .name = "Ana", .count = 1 }));
    try expectFmt("Ana, você tem 2 mensagens.", pt.fmt(.messages, .{ .name = "Ana", .count = 2 }));
}

test "fmt accepts any integer type for count, using its absolute value" {
    const l: TestTranslator = .{ .language = .en };

    try expectFmt("Ana, you have one message.", l.fmt(.messages, .{ .name = "Ana", .count = @as(u8, 1) }));
    try expectFmt("Ana, you have one message.", l.fmt(.messages, .{ .name = "Ana", .count = @as(i64, -1) }));
    try expectFmt("Ana, you have 1000 messages.", l.fmt(.messages, .{ .name = "Ana", .count = @as(u128, 1000) }));
}

test "t and get return the other form of plural keys" {
    const l: TestTranslator = .{ .language = .en };

    try testing.expectEqualStrings("{name}, you have {count} messages.", l.t(.messages));
    try testing.expectEqualStrings("{name}, you have one message.", l.message(.messages).?.form(.one));
}

test "count selects the form of plural overlay messages" {
    var overlay: TestTranslator.Overlay = .empty;
    overlay.setPlural(.en, .items, .{ .one = "one item", .other = "{count} items" });
    const l: TestTranslator = .{ .language = .en, .overlay = &overlay };

    try expectFmt("one item", l.fmt(.items, .{ .count = 1, .place = "here" }));
    try expectFmt("2 items", l.fmt(.items, .{ .count = 2, .place = "here" }));

    overlay.remove(.en, .items);
    try expectFmt("1 items in here", l.fmt(.items, .{ .count = 1, .place = "here" }));
}

test "plural rules come from the language tags" {
    try testing.expectEqual(.one, TestTranslator.plural_rules.get(.en));
    try testing.expectEqual(.zero_one_million, TestTranslator.plural_rules.get(.@"pt-BR"));
    try testing.expectEqual(.one_million, TestTranslator.plural_rules.get(.es));

    const es: TestTranslator = .{ .language = .es };
    try testing.expectEqual(.many, es.pluralCategory(1_000_000));
}

test "Message.form falls back to other" {
    const message: Message = .{ .one = "one", .other = "other" };

    try testing.expectEqualStrings("one", message.form(.one));
    try testing.expectEqualStrings("other", message.form(.few));
    try testing.expect(message.isPlural());
    try testing.expect(!Message.text("x").isPlural());
}
