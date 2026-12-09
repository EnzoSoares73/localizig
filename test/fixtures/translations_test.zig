const std = @import("std");
const i18n = @import("translations");

const expectEqualStrings = std.testing.expectEqualStrings;

test "generated translator translates keys" {
    const l: i18n.Translator = .{ .language = .en };

    try expectEqualStrings("Hello", l.t(.greeting));
    try expectEqualStrings("Início", l.in(.@"pt-BR").t(.@"home.title"));
    try expectEqualStrings("farewell", l.in(.@"pt-BR").t(.farewell));
}

test "keys namespace mirrors the translation files" {
    const l: i18n.Translator = .{ .language = .en };

    try expectEqualStrings("Home", l.t(i18n.keys.home.title));
    try expectEqualStrings("Save", l.t(i18n.keys.menu.file.save));
    try expectEqualStrings("Key", l.t(i18n.keys.Key));
    try expectEqualStrings("Language", l.t(i18n.keys.Language));
    try expectEqualStrings("localizig", l.t(i18n.keys.localizig));
}

test "parseLanguage finds generated languages" {
    try std.testing.expectEqual(.@"pt-BR", i18n.Translator.parseLanguage("pt_BR.UTF-8"));
}
