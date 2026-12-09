//! Placeholders are `{name}` where `name` is an identifier (`[A-Za-z_][A-Za-z0-9_]*`).
//! Any other brace is literal text. Shared by the translator and the generator.

const std = @import("std");

pub const Placeholder = struct {
    /// Index of the opening brace.
    start: usize,
    /// Index one past the closing brace.
    end: usize,
    name: []const u8,
};

/// Returns the first placeholder at or after `index`, or null if there is none.
pub fn next(text: []const u8, index: usize) ?Placeholder {
    var i = index;
    while (std.mem.indexOfScalarPos(u8, text, i, '{')) |open| {
        const close = std.mem.indexOfScalarPos(u8, text, open + 1, '}') orelse return null;
        const name = text[open + 1 .. close];
        if (isIdentifier(name)) return .{ .start = open, .end = close + 1, .name = name };
        i = open + 1;
    }
    return null;
}

pub fn isIdentifier(name: []const u8) bool {
    if (name.len == 0) return false;
    if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') return false;
    for (name[1..]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

/// Returns true if `text` contains the placeholder `name`.
pub fn contains(text: []const u8, name: []const u8) bool {
    var i: usize = 0;
    while (next(text, i)) |p| : (i = p.end) {
        if (std.mem.eql(u8, p.name, name)) return true;
    }
    return false;
}

const testing = std.testing;

test "next finds identifier placeholders and skips other braces" {
    const text = "{} {1} {a b} {{x}} {_y2} {";
    const first = next(text, 0).?;
    try testing.expectEqualStrings("x", first.name);
    try testing.expectEqual(14, first.start);
    try testing.expectEqual(17, first.end);
    try testing.expectEqualStrings("_y2", next(text, first.end).?.name);
    try testing.expectEqual(null, next(text, 25));
}

test "contains" {
    try testing.expect(contains("Hello, {name}!", "name"));
    try testing.expect(!contains("Hello, {name}!", "nam"));
    try testing.expect(!contains("Hello, { name }!", "name"));
}
