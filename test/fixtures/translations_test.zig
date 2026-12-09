const std = @import("std");
const translations = @import("translations");

test "generated translations work with Localizig" {
    var l = translations.Translator.initStatic(std.testing.allocator, .en, &translations.table);
    defer l.deinit();

    try std.testing.expectEqualStrings("Hello", l.t(.greeting, .{}));
    try std.testing.expectEqualStrings("Início", l.t(.@"home.title", .{ .language = .@"pt-BR" }));
    try std.testing.expectEqualStrings("farewell", l.t(.farewell, .{ .language = .@"pt-BR" }));
}
