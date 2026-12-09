# A localization library for zig

This library provides a simple and efficient way to localize your Zig applications.

## Installation

```sh
zig fetch --save git+https://github.com/EnzoSoares73/localizig
```

Then in your `build.zig`:

```zig
const localizig_dep = b.dependency("localizig", .{ 
        .target = target, 
        .optimize = optimize 
});

_ = localizig.addMakeTranslations(b, .{});
}
```

## Translation files

Create one file per language in `localization/`. The file name is the language tag.

```
localization/
  en.zig
  pt-BR.zig
```

Each file contains only `pub const` declarations whose values are string literals, `null` or nested structs:

```zig
pub const greeting = "Hello";
pub const farewell = "Goodbye";

pub const home = struct {
    pub const title = "Home";
};
```

Nested structs become dotted keys, so the example above defines `greeting`, `farewell` and `home.title`.
`null` marks a key that has not been translated yet; `t` falls back to the key name for it.

## Generating translations

```sh
zig build maketranslations
```

This reads every file in `localization/` and:

- writes `src/translations.zig` with the `Language` and `Key` enums, a `Translator` type and a `table` with every translation;
- adds every key that exists in some file but is missing from another as `null`, so translators can find what is left to do.

The keys are the union of all files. Commit `src/translations.zig` together with the translation files.

To verify in CI that everything is up to date without writing files, pass the `--check` flag. It lists files with missing keys or an outdated output and exits with code 1:

```sh
zig build maketranslations -- --check
```

The paths can be changed through `addMakeTranslations` options:

```zig
_ = localizig.addMakeTranslations(b, .{
    .source_dir = "i18n",
    .output = "src/generated/i18n.zig",
});
```

## Usage

```zig
const std = @import("std");
const translations = @import("translations.zig");

pub fn main(init: std.process.Init) !void {
    var l = translations.Translator.initStatic(init.gpa, .en, &translations.table);
    defer l.deinit();

    std.debug.print("{s}\n", .{l.t(.greeting, .{})});
    std.debug.print("{s}\n", .{l.t(.@"home.title", .{ .language = .@"pt-BR" })});
}
```

Translations can also be added or overridden at runtime with `put`, which copies the value and takes precedence over the generated table.

A complete project is available in [`examples/basic`](examples/basic).
