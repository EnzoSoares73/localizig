const std = @import("std");
const i18n = @import("i18n");

pub fn main() void {
    const l: i18n.Translator = .{ .language = .en };

    std.debug.print("{s}\n", .{l.t(.greeting)});
    std.debug.print("{s}\n", .{l.in(.@"pt-BR").t(i18n.keys.home.title)});
    std.debug.print("{f}\n", .{l.fmt(.welcome, .{ .name = "Ana", .count = 1 })});
    std.debug.print("{f}\n", .{l.fmt(.welcome, .{ .name = "Ana", .count = 3 })});
}
