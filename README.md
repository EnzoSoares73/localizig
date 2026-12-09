# A localization library for zig

This library provides a simple and efficient way to localize your Zig applications.

## Installation

```sh
zig fetch --save git+https://github.com/EnzoSoares73/localizig
```

Then in your `build.zig`, generate the translations module and import it:

```zig
const std = @import("std");
const localizig = @import("localizig");

pub fn build(b: *std.Build) void {
    // ...
    exe.root_module.addImport("i18n", localizig.addTranslations(b, .{}));
}
```

The module is generated from your translation files during the build and regenerated whenever one of them changes, so there is nothing to commit.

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

Each key is available both as an enum value (`.greeting`, `.@"home.title"`) and as a nested declaration in `keys` (`i18n.keys.home.title`).

## Adding missing keys

```sh
zig build maketranslations
```

This adds every key that exists in some file but is missing from another as `null`, so translators can find what is left to do. The keys are the union of all files.

To verify in CI that no file is missing keys, without writing anything, pass the `--check` flag. It lists the files with missing keys and exits with code 1:

```sh
zig build maketranslations -- --check
```

The directory and step name can be changed through `addTranslations` options:

```zig
const i18n = localizig.addTranslations(b, .{
    .source_dir = "i18n",
    .step_name = "i18n", // or null to not add the step
});
```

## Usage

```zig
const std = @import("std");
const i18n = @import("i18n");

pub fn main() void {
    const l: i18n.Translator = .{ .language = .en };

    std.debug.print("{s}\n", .{l.t(.greeting)});
    std.debug.print("{s}\n", .{l.in(.@"pt-BR").t(i18n.keys.home.title)});
}
```

`t` returns the translation in the translator's language, or the key name if there is none. `get` returns `null` instead.
`in` returns a copy of the translator that uses another language.
The translator is two words, never allocates and needs no `deinit`.

### Interpolation

A `{name}` in a translation is a placeholder, where `name` is an identifier (letters, digits and `_`, not starting with a digit). Any other brace is literal text.

```zig
pub const welcome = "Welcome, {name}! You have {count} new messages.";
```

`fmt` returns a value that writes the translation with the placeholders filled in. Print it with `{f}`:

```zig
std.debug.print("{f}\n", .{l.fmt(.welcome, .{ .name = "Ana", .count = 3 })});

const text = try std.fmt.allocPrint(gpa, "{f}", .{l.fmt(.welcome, .{ .name = "Ana", .count = 3 })});
defer gpa.free(text);
```

The arguments are checked at compile time against the placeholders the key uses in every language: a missing argument or one no language uses is a compile error.
Strings are written as text, numbers in decimal, enums by tag name, and values with a `format` method through it.
`t` returns the translation with its placeholders unchanged.

`zig build maketranslations` warns when a translation does not use a placeholder that another language uses for the same key.

### Choosing a language

To pick a language from the environment or an `Accept-Language` header, use `parseLanguage`.
It ignores case, treats `_` as `-`, strips POSIX suffixes such as `.UTF-8`, and falls back to the primary subtag, so `pt` and `pt-PT` match `pt-BR`:

```zig
const language = i18n.Translator.parseLanguage("pt_BR.UTF-8") orelse .en;
```

### Runtime overrides

To override strings at runtime (for example from a file or a server), build an overlay table and point the translator at it.
Non-null entries in the overlay take precedence over the generated table; `null` entries fall through to it.
The overlay and its strings are owned by you and must outlive the translator. Changes to the overlay are seen immediately.

```zig
var overlay = i18n.Translator.empty_table;
overlay.getPtr(.en).set(.greeting, "Hi");

const l: i18n.Translator = .{ .language = .en, .overlay = &overlay };
```

A complete project is available in [`examples/basic`](examples/basic).
