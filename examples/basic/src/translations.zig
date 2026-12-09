const localizig = @import("localizig");

pub const Language = enum {
    en,
    @"pt-BR",
};

pub const Key = enum {
    farewell,
    greeting,
    @"home.title",
};

pub const Translator = localizig.Localizig(Language, Key);

pub const table: Translator.Table = .init(.{
    .en = .init(.{
        .farewell = "Goodbye",
        .greeting = "Hello",
        .@"home.title" = "Home",
    }),
    .@"pt-BR" = .init(.{
        .farewell = "Tchau",
        .greeting = "Olá",
        .@"home.title" = "Início",
    }),
});
