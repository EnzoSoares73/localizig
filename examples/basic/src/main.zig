const std = @import("std");
const translations = @import("translations.zig");

pub fn main(init: std.process.Init) !void {
    var l = translations.Translator.initStatic(init.gpa, .en, &translations.table);
    defer l.deinit();

    std.debug.print("{s}\n", .{l.t(.greeting, .{})});
    std.debug.print("{s}\n", .{l.t(.@"home.title", .{ .language = .@"pt-BR" })});
}
