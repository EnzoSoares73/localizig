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

test "generated translator interpolates placeholders" {
    const l: i18n.Translator = .{ .language = .@"pt-BR" };
    var buffer: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{f}", .{l.fmt(.welcome, .{ .name = "Ana", .count = 2 })});

    try expectEqualStrings("Bem-vindo, Ana! Você tem 2 novas mensagens.", text);
}

test "generated translator selects plural forms" {
    const l: i18n.Translator = .{ .language = .en };
    var buffer: [128]u8 = undefined;

    try expectEqualStrings("Welcome, Ana! You have one new message.", try std.fmt.bufPrint(&buffer, "{f}", .{l.fmt(.welcome, .{ .name = "Ana", .count = 1 })}));
    try expectEqualStrings("Bem-vindo, Ana! Você tem 0 nova mensagem.", try std.fmt.bufPrint(&buffer, "{f}", .{l.in(.@"pt-BR").fmt(.welcome, .{ .name = "Ana", .count = 0 })}));
    try expectEqualStrings("Bem-vindo, Ana! Você tem 1000000 de novas mensagens.", try std.fmt.bufPrint(&buffer, "{f}", .{l.in(.@"pt-BR").fmt(.welcome, .{ .name = "Ana", .count = 1_000_000 })}));
}
