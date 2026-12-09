const std = @import("std");

pub const Category = enum { zero, one, two, few, many, other };

pub const CategorySet = std.EnumSet(Category);

pub const Rule = enum {
    other,
    one,
    zero_one,
    one_million,
    zero_one_million,
    east_slavic,
    south_slavic,
    polish,
    czech,
    slovenian,
    lithuanian,
    latvian,
    romanian,
    arabic,
    hebrew,
    irish,
    welsh,
    icelandic,
    filipino,

    pub fn category(rule: Rule, n: u64) Category {
        const n10 = n % 10;
        const n100 = n % 100;
        return switch (rule) {
            .other => .other,
            .one => if (n == 1) .one else .other,
            .zero_one => if (n <= 1) .one else .other,
            .one_million => if (n == 1) .one else if (n != 0 and n % 1_000_000 == 0) .many else .other,
            .zero_one_million => if (n <= 1) .one else if (n % 1_000_000 == 0) .many else .other,
            .east_slavic => if (n10 == 1 and n100 != 11)
                .one
            else if (n10 >= 2 and n10 <= 4 and !(n100 >= 12 and n100 <= 14))
                .few
            else
                .many,
            .south_slavic => if (n10 == 1 and n100 != 11)
                .one
            else if (n10 >= 2 and n10 <= 4 and !(n100 >= 12 and n100 <= 14))
                .few
            else
                .other,
            .polish => if (n == 1)
                .one
            else if (n10 >= 2 and n10 <= 4 and !(n100 >= 12 and n100 <= 14))
                .few
            else
                .many,
            .czech => if (n == 1) .one else if (n >= 2 and n <= 4) .few else .other,
            .slovenian => switch (n100) {
                1 => .one,
                2 => .two,
                3, 4 => .few,
                else => .other,
            },
            .lithuanian => if (n100 >= 11 and n100 <= 19)
                .other
            else if (n10 == 1)
                .one
            else if (n10 >= 2)
                .few
            else
                .other,
            .latvian => if (n10 == 0 or (n100 >= 11 and n100 <= 19))
                .zero
            else if (n10 == 1)
                .one
            else
                .other,
            .romanian => if (n == 1)
                .one
            else if (n == 0 or (n100 >= 1 and n100 <= 19))
                .few
            else
                .other,
            .arabic => if (n == 0)
                .zero
            else if (n == 1)
                .one
            else if (n == 2)
                .two
            else if (n100 >= 3 and n100 <= 10)
                .few
            else if (n100 >= 11)
                .many
            else
                .other,
            .hebrew => if (n == 1) .one else if (n == 2) .two else .other,
            .irish => switch (n) {
                1 => .one,
                2 => .two,
                3...6 => .few,
                7...10 => .many,
                else => .other,
            },
            .welsh => switch (n) {
                0 => .zero,
                1 => .one,
                2 => .two,
                3 => .few,
                6 => .many,
                else => .other,
            },
            .icelandic => if (n10 == 1 and n100 != 11) .one else .other,
            .filipino => if (n10 == 4 or n10 == 6 or n10 == 9) .other else .one,
        };
    }

    pub fn categories(rule: Rule) CategorySet {
        return switch (rule) {
            .other => set(&.{}),
            .one, .zero_one, .icelandic, .filipino => set(&.{.one}),
            .one_million, .zero_one_million => set(&.{ .one, .many }),
            .east_slavic, .polish, .czech, .lithuanian => set(&.{ .one, .few, .many }),
            .south_slavic, .romanian => set(&.{ .one, .few }),
            .slovenian => set(&.{ .one, .two, .few }),
            .latvian => set(&.{ .zero, .one }),
            .arabic, .welsh => set(&.{ .zero, .one, .two, .few, .many }),
            .hebrew => set(&.{ .one, .two }),
            .irish => set(&.{ .one, .two, .few, .many }),
        };
    }

    pub fn integerCategories(rule: Rule) CategorySet {
        return switch (rule) {
            .czech, .lithuanian => set(&.{ .one, .few, .other }),
            .east_slavic, .polish => .initMany(&.{ .one, .few, .many }),
            else => rule.categories(),
        };
    }

    fn set(comptime extra: []const Category) CategorySet {
        var result: CategorySet = .initOne(.other);
        for (extra) |c| result.insert(c);
        return result;
    }
};

const Language = struct { []const u8, Rule };

const regional: []const Language = &.{
    .{ "pt-PT", .one_million },
};

const languages: []const Language = &.{
    .{ "bm", .other },        .{ "bo", .other },            .{ "dz", .other },            .{ "id", .other },
    .{ "ig", .other },        .{ "ii", .other },            .{ "in", .other },            .{ "ja", .other },
    .{ "jv", .other },        .{ "kea", .other },           .{ "km", .other },            .{ "ko", .other },
    .{ "lo", .other },        .{ "ms", .other },            .{ "my", .other },            .{ "sah", .other },
    .{ "ses", .other },       .{ "sg", .other },            .{ "su", .other },            .{ "th", .other },
    .{ "to", .other },        .{ "vi", .other },            .{ "wo", .other },            .{ "yo", .other },
    .{ "yue", .other },       .{ "zh", .other },            .{ "af", .one },              .{ "an", .one },
    .{ "ast", .one },         .{ "az", .one },              .{ "bg", .one },              .{ "ce", .one },
    .{ "chr", .one },         .{ "ckb", .one },             .{ "da", .one },              .{ "de", .one },
    .{ "dv", .one },          .{ "ee", .one },              .{ "el", .one },              .{ "en", .one },
    .{ "eo", .one },          .{ "et", .one },              .{ "eu", .one },              .{ "fi", .one },
    .{ "fo", .one },          .{ "fur", .one },             .{ "fy", .one },              .{ "gl", .one },
    .{ "gsw", .one },         .{ "ha", .one },              .{ "haw", .one },             .{ "hu", .one },
    .{ "ia", .one },          .{ "io", .one },              .{ "ka", .one },              .{ "kk", .one },
    .{ "kl", .one },          .{ "ks", .one },              .{ "ku", .one },              .{ "ky", .one },
    .{ "lb", .one },          .{ "lg", .one },              .{ "ml", .one },              .{ "mn", .one },
    .{ "mr", .one },          .{ "nb", .one },              .{ "nd", .one },              .{ "ne", .one },
    .{ "nl", .one },          .{ "nn", .one },              .{ "no", .one },              .{ "ny", .one },
    .{ "om", .one },          .{ "or", .one },              .{ "os", .one },              .{ "pap", .one },
    .{ "ps", .one },          .{ "rm", .one },              .{ "sc", .one },              .{ "sd", .one },
    .{ "sn", .one },          .{ "so", .one },              .{ "sq", .one },              .{ "ss", .one },
    .{ "st", .one },          .{ "sv", .one },              .{ "sw", .one },              .{ "syr", .one },
    .{ "ta", .one },          .{ "te", .one },              .{ "tk", .one },              .{ "tn", .one },
    .{ "tr", .one },          .{ "ts", .one },              .{ "ug", .one },              .{ "ur", .one },
    .{ "uz", .one },          .{ "ve", .one },              .{ "xh", .one },              .{ "yi", .one },
    .{ "ak", .zero_one },     .{ "am", .zero_one },         .{ "as", .zero_one },         .{ "bho", .zero_one },
    .{ "bn", .zero_one },     .{ "doi", .zero_one },        .{ "fa", .zero_one },         .{ "ff", .zero_one },
    .{ "gu", .zero_one },     .{ "hi", .zero_one },         .{ "hy", .zero_one },         .{ "kab", .zero_one },
    .{ "kn", .zero_one },     .{ "ln", .zero_one },         .{ "mg", .zero_one },         .{ "nso", .zero_one },
    .{ "pa", .zero_one },     .{ "pcm", .zero_one },        .{ "si", .zero_one },         .{ "ti", .zero_one },
    .{ "wa", .zero_one },     .{ "zu", .zero_one },         .{ "ca", .one_million },      .{ "es", .one_million },
    .{ "it", .one_million },  .{ "fr", .zero_one_million }, .{ "pt", .zero_one_million }, .{ "be", .east_slavic },
    .{ "ru", .east_slavic },  .{ "uk", .east_slavic },      .{ "bs", .south_slavic },     .{ "hr", .south_slavic },
    .{ "sh", .south_slavic }, .{ "sr", .south_slavic },     .{ "pl", .polish },           .{ "cs", .czech },
    .{ "sk", .czech },        .{ "sl", .slovenian },        .{ "dsb", .slovenian },       .{ "hsb", .slovenian },
    .{ "lt", .lithuanian },   .{ "lv", .latvian },          .{ "ro", .romanian },         .{ "mo", .romanian },
    .{ "ar", .arabic },       .{ "he", .hebrew },           .{ "iw", .hebrew },           .{ "ga", .irish },
    .{ "cy", .welsh },        .{ "is", .icelandic },        .{ "mk", .icelandic },        .{ "fil", .filipino },
    .{ "tl", .filipino },
};

pub fn ruleFor(tag: []const u8) ?Rule {
    for (regional) |entry| {
        if (tagEql(entry[0], tag)) return entry[1];
    }
    const primary = tag[0 .. std.mem.indexOfAny(u8, tag, "-_") orelse tag.len];
    for (languages) |entry| {
        if (tagEql(entry[0], primary)) return entry[1];
    }
    return null;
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

fn expectCategories(rule: Rule, expected: []const struct { u64, Category }) !void {
    for (expected) |entry| {
        testing.expectEqual(entry[1], rule.category(entry[0])) catch |err| {
            std.debug.print("{t}.category({d})\n", .{ rule, entry[0] });
            return err;
        };
    }
}

test "ruleFor finds languages by full tag, then primary subtag" {
    try testing.expectEqual(.one, ruleFor("en"));
    try testing.expectEqual(.one, ruleFor("en-US"));
    try testing.expectEqual(.zero_one_million, ruleFor("pt-BR"));
    try testing.expectEqual(.zero_one_million, ruleFor("pt"));
    try testing.expectEqual(.one_million, ruleFor("pt-PT"));
    try testing.expectEqual(.one_million, ruleFor("PT_pt"));
    try testing.expectEqual(.east_slavic, ruleFor("ru"));
    try testing.expectEqual(.other, ruleFor("zh-Hant"));
    try testing.expectEqual(null, ruleFor("tlh"));
}

test "every language is listed once" {
    for (languages, 0..) |a, i| {
        for (languages[i + 1 ..]) |b| {
            try testing.expect(!tagEql(a[0], b[0]));
        }
    }
}

test "integer categories are exactly the categories integers produce" {
    for (std.enums.values(Rule)) |rule| {
        var seen: CategorySet = .empty;
        var n: u64 = 0;
        while (n <= 2_000_100) : (n += if (n < 1100) 1 else 997) {
            seen.insert(rule.category(n));
        }
        for ([_]u64{ 1_000_000, 2_000_000, 3_000_000 }) |million| seen.insert(rule.category(million));
        try testing.expect(seen.eql(rule.integerCategories()));
        try testing.expect(rule.integerCategories().subsetOf(rule.categories()));
    }
}

test "english" {
    try expectCategories(.one, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .other }, .{ 11, .other }, .{ 21, .other } });
}

test "french and brazilian portuguese" {
    try expectCategories(.zero_one_million, &.{ .{ 0, .one }, .{ 1, .one }, .{ 2, .other }, .{ 1_000_000, .many }, .{ 1_000_001, .other } });
}

test "spanish, italian, catalan and european portuguese" {
    try expectCategories(.one_million, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .other }, .{ 1_000_000, .many }, .{ 2_000_000, .many }, .{ 1_000_001, .other } });
}

test "russian" {
    try expectCategories(.east_slavic, &.{
        .{ 0, .many },  .{ 1, .one },   .{ 2, .few },    .{ 4, .few },    .{ 5, .many },
        .{ 11, .many }, .{ 12, .many }, .{ 14, .many },  .{ 21, .one },   .{ 22, .few },
        .{ 25, .many }, .{ 101, .one }, .{ 111, .many }, .{ 112, .many }, .{ 1001, .one },
    });
}

test "croatian" {
    try expectCategories(.south_slavic, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .few }, .{ 5, .other }, .{ 11, .other }, .{ 21, .one }, .{ 22, .few } });
}

test "polish" {
    try expectCategories(.polish, &.{ .{ 0, .many }, .{ 1, .one }, .{ 2, .few }, .{ 5, .many }, .{ 12, .many }, .{ 21, .many }, .{ 22, .few }, .{ 112, .many } });
}

test "czech" {
    try expectCategories(.czech, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .few }, .{ 4, .few }, .{ 5, .other }, .{ 21, .other } });
}

test "slovenian" {
    try expectCategories(.slovenian, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .two }, .{ 3, .few }, .{ 5, .other }, .{ 101, .one }, .{ 102, .two }, .{ 104, .few } });
}

test "lithuanian" {
    try expectCategories(.lithuanian, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .few }, .{ 9, .few }, .{ 10, .other }, .{ 11, .other }, .{ 19, .other }, .{ 21, .one }, .{ 22, .few } });
}

test "latvian" {
    try expectCategories(.latvian, &.{ .{ 0, .zero }, .{ 1, .one }, .{ 2, .other }, .{ 10, .zero }, .{ 11, .zero }, .{ 19, .zero }, .{ 21, .one }, .{ 111, .zero } });
}

test "romanian" {
    try expectCategories(.romanian, &.{ .{ 0, .few }, .{ 1, .one }, .{ 2, .few }, .{ 19, .few }, .{ 20, .other }, .{ 101, .few }, .{ 120, .other } });
}

test "arabic" {
    try expectCategories(.arabic, &.{ .{ 0, .zero }, .{ 1, .one }, .{ 2, .two }, .{ 3, .few }, .{ 10, .few }, .{ 11, .many }, .{ 99, .many }, .{ 100, .other }, .{ 102, .other }, .{ 103, .few }, .{ 111, .many } });
}

test "hebrew" {
    try expectCategories(.hebrew, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .two }, .{ 3, .other }, .{ 20, .other } });
}

test "irish" {
    try expectCategories(.irish, &.{ .{ 0, .other }, .{ 1, .one }, .{ 2, .two }, .{ 3, .few }, .{ 6, .few }, .{ 7, .many }, .{ 10, .many }, .{ 11, .other } });
}

test "welsh" {
    try expectCategories(.welsh, &.{ .{ 0, .zero }, .{ 1, .one }, .{ 2, .two }, .{ 3, .few }, .{ 4, .other }, .{ 6, .many }, .{ 7, .other } });
}

test "icelandic" {
    try expectCategories(.icelandic, &.{ .{ 0, .other }, .{ 1, .one }, .{ 11, .other }, .{ 21, .one }, .{ 111, .other } });
}

test "filipino" {
    try expectCategories(.filipino, &.{ .{ 0, .one }, .{ 1, .one }, .{ 4, .other }, .{ 6, .other }, .{ 9, .other }, .{ 10, .one }, .{ 14, .other } });
}
