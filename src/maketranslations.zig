const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const placeholder = @import("placeholder.zig");
const plural = @import("plural.zig");
const Io = std.Io;

pub const Source = struct {
    language: []const u8,
    path: []const u8,
    text: [:0]const u8,
};

pub const Diagnostic = struct {
    severity: Severity,
    path: []const u8,
    line: usize,
    column: usize,
    message: []const u8,

    pub const Severity = enum { @"error", warning };
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    diagnostics: []const Diagnostic,
    output: ?[]const u8,
    updates: []const ?[:0]const u8,

    pub fn deinit(result: *Result) void {
        result.arena.deinit();
        result.* = undefined;
    }

    pub fn hasErrors(result: Result) bool {
        for (result.diagnostics) |diagnostic| {
            if (diagnostic.severity == .@"error") return true;
        }
        return false;
    }
};

const Message = struct {
    forms: std.EnumArray(plural.Category, ?[]const u8),
    plural: bool,

    fn text(value: []const u8) Message {
        var forms: std.EnumArray(plural.Category, ?[]const u8) = .initFill(null);
        forms.set(.other, value);
        return .{ .forms = forms, .plural = false };
    }

    fn usesPlaceholder(message: Message, name: []const u8) bool {
        for (message.forms.values) |form| {
            if (placeholder.contains(form orelse continue, name)) return true;
        }
        return false;
    }
};

const Entry = struct {
    line: usize,
    column: usize,
    kind: Kind,

    const Kind = union(enum) {
        value: ?Message,
        scope: *Scope,
    };
};

const Scope = struct {
    depth: usize,
    insert_before: ?usize,
    entries: std.StringArrayHashMapUnmanaged(Entry) = .empty,
};

const Shape = struct {
    entries: std.StringArrayHashMapUnmanaged(ShapeEntry) = .empty,

    fn sortRecursive(shape: *Shape) void {
        shape.entries.sort(struct {
            keys: []const []const u8,

            pub fn lessThan(ctx: @This(), a: usize, b: usize) bool {
                return std.mem.lessThan(u8, ctx.keys[a], ctx.keys[b]);
            }
        }{ .keys = shape.entries.keys() });
        for (shape.entries.values()) |entry| {
            switch (entry.kind) {
                .scope => |child| child.sortRecursive(),
                .value => {},
            }
        }
    }
};

const ShapeEntry = struct {
    source: *const Source,
    line: usize,
    column: usize,
    kind: union(enum) {
        value: struct { translated: bool },
        scope: *Shape,
    },
};

const Key = struct {
    name: []const u8,
    segments: []const []const u8,
};

const Generator = struct {
    arena: Allocator,
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    fn report(
        g: *Generator,
        severity: Diagnostic.Severity,
        path: []const u8,
        line: usize,
        column: usize,
        comptime fmt: []const u8,
        args: anytype,
    ) Allocator.Error!void {
        try g.diagnostics.append(g.arena, .{
            .severity = severity,
            .path = path,
            .line = line,
            .column = column,
            .message = try std.fmt.allocPrint(g.arena, fmt, args),
        });
    }

    fn fail(
        g: *Generator,
        ast: *const Ast,
        source: *const Source,
        token: Ast.TokenIndex,
        comptime fmt: []const u8,
        args: anytype,
    ) Allocator.Error!bool {
        const location = ast.tokenLocation(0, token);
        try g.report(.@"error", source.path, location.line + 1, location.column + 1, fmt, args);
        return false;
    }

    fn parseFile(g: *Generator, source: *const Source) Allocator.Error!?*Scope {
        const ast = try Ast.parse(g.arena, source.text, .{});
        if (ast.errors.len > 0) {
            const parse_error = ast.errors[0];
            var message: Io.Writer.Allocating = .init(g.arena);
            ast.renderError(parse_error, &message.writer) catch return error.OutOfMemory;
            _ = try g.fail(&ast, source, parse_error.token, "{s}", .{message.written()});
            return null;
        }

        const root = try g.arena.create(Scope);
        root.* = .{ .depth = 0, .insert_before = null };
        if (!try g.parseMembers(&ast, source, ast.rootDecls(), root)) return null;
        return root;
    }

    fn parseMembers(
        g: *Generator,
        ast: *const Ast,
        source: *const Source,
        members: []const Ast.Node.Index,
        scope: *Scope,
    ) Allocator.Error!bool {
        var ok = true;
        for (members) |member| {
            if (!try g.parseMember(ast, source, member, scope)) ok = false;
        }
        return ok;
    }

    fn parseMember(
        g: *Generator,
        ast: *const Ast,
        source: *const Source,
        member: Ast.Node.Index,
        scope: *Scope,
    ) Allocator.Error!bool {
        const invalid_declaration = "only `pub const name = value;` declarations are allowed";
        const decl = ast.fullVarDecl(member) orelse
            return g.fail(ast, source, ast.firstToken(member), invalid_declaration, .{});

        if (decl.visib_token == null or
            decl.extern_export_token != null or
            decl.threadlocal_token != null or
            decl.comptime_token != null or
            ast.tokenTag(decl.ast.mut_token) != .keyword_const or
            decl.ast.type_node != .none or
            decl.ast.align_node != .none or
            decl.ast.addrspace_node != .none or
            decl.ast.section_node != .none)
        {
            return g.fail(ast, source, decl.firstToken(), invalid_declaration, .{});
        }

        const name_token = decl.ast.mut_token + 1;
        const name = try g.identifierName(ast, source, name_token) orelse return false;
        if (std.mem.indexOfScalar(u8, name, '.') != null) {
            return g.fail(ast, source, name_token, "key '{s}' cannot contain '.', use a nested struct instead", .{name});
        }
        if (scope.entries.contains(name)) {
            return g.fail(ast, source, name_token, "duplicate key '{s}'", .{name});
        }

        const init_node = decl.ast.init_node.unwrap() orelse
            return g.fail(ast, source, decl.firstToken(), invalid_declaration, .{});
        const kind = try g.parseValue(ast, source, init_node, scope.depth) orelse return false;

        const location = ast.tokenLocation(0, name_token);
        try scope.entries.put(g.arena, name, .{
            .line = location.line + 1,
            .column = location.column + 1,
            .kind = kind,
        });
        return true;
    }

    fn identifierName(g: *Generator, ast: *const Ast, source: *const Source, token: Ast.TokenIndex) Allocator.Error!?[]const u8 {
        const slice = ast.tokenSlice(token);
        if (slice[0] != '@') return slice;
        return std.zig.string_literal.parseAlloc(g.arena, slice[1..]) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLiteral => {
                _ = try g.fail(ast, source, token, "invalid identifier", .{});
                return null;
            },
        };
    }

    fn parseValue(
        g: *Generator,
        ast: *const Ast,
        source: *const Source,
        node: Ast.Node.Index,
        depth: usize,
    ) Allocator.Error!?Entry.Kind {
        switch (ast.nodeTag(node)) {
            .string_literal, .multiline_string_literal => {
                const value = try g.parseString(ast, source, node) orelse return null;
                return .{ .value = .text(value) };
            },
            .identifier => {
                if (isNull(ast, node)) return .{ .value = null };
            },
            .struct_init_dot,
            .struct_init_dot_comma,
            .struct_init_dot_two,
            .struct_init_dot_two_comma,
            => {
                const message = try g.parsePlural(ast, source, node) orelse return null;
                return .{ .value = message };
            },
            .container_decl,
            .container_decl_trailing,
            .container_decl_two,
            .container_decl_two_trailing,
            => {
                var buffer: [2]Ast.Node.Index = undefined;
                const container = ast.fullContainerDecl(&buffer, node).?;
                if (container.layout_token == null and ast.tokenTag(container.ast.main_token) == .keyword_struct) {
                    const scope = try g.arena.create(Scope);
                    scope.* = .{
                        .depth = depth + 1,
                        .insert_before = ast.tokenStart(ast.lastToken(node)),
                    };
                    if (!try g.parseMembers(ast, source, container.ast.members, scope)) return null;
                    return .{ .scope = scope };
                }
            },
            else => {},
        }
        _ = try g.fail(ast, source, ast.firstToken(node), "value must be a string literal, `null`, plural forms `.{{ .one = ..., .other = ... }}` or `struct {{ ... }}`", .{});
        return null;
    }

    fn parseString(g: *Generator, ast: *const Ast, source: *const Source, node: Ast.Node.Index) Allocator.Error!?[]const u8 {
        switch (ast.nodeTag(node)) {
            .string_literal => {
                const token = ast.nodeMainToken(node);
                return std.zig.string_literal.parseAlloc(g.arena, ast.tokenSlice(token)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidLiteral => {
                        _ = try g.fail(ast, source, token, "invalid string literal", .{});
                        return null;
                    },
                };
            },
            .multiline_string_literal => {
                const first, const last = ast.nodeData(node).token_and_token;
                var value: std.ArrayList(u8) = .empty;
                var token = first;
                while (token <= last) : (token += 1) {
                    if (token != first) try value.append(g.arena, '\n');
                    try value.appendSlice(g.arena, std.mem.trimEnd(u8, ast.tokenSlice(token)[2..], "\r\n"));
                }
                return value.items;
            },
            else => unreachable,
        }
    }

    fn parsePlural(g: *Generator, ast: *const Ast, source: *const Source, node: Ast.Node.Index) Allocator.Error!?Message {
        var buffer: [2]Ast.Node.Index = undefined;
        const init = ast.fullStructInit(&buffer, node).?;
        var forms: std.EnumArray(plural.Category, ?[]const u8) = .initFill(null);
        var seen: plural.CategorySet = .empty;
        var ok = true;
        for (init.ast.fields) |field| {
            const name_token = ast.firstToken(field) - 2;
            const name = try g.identifierName(ast, source, name_token) orelse {
                ok = false;
                continue;
            };
            const category = std.meta.stringToEnum(plural.Category, name) orelse {
                _ = try g.fail(ast, source, name_token, "'{s}' is not a plural category, expected zero, one, two, few, many or other", .{name});
                ok = false;
                continue;
            };
            if (seen.contains(category)) {
                _ = try g.fail(ast, source, name_token, "duplicate plural form '{s}'", .{name});
                ok = false;
                continue;
            }
            seen.insert(category);
            switch (ast.nodeTag(field)) {
                .string_literal, .multiline_string_literal => {
                    forms.set(category, try g.parseString(ast, source, field) orelse {
                        ok = false;
                        continue;
                    });
                },
                .identifier => if (!isNull(ast, field)) {
                    _ = try g.fail(ast, source, ast.firstToken(field), "plural form must be a string literal or `null`", .{});
                    ok = false;
                },
                else => {
                    _ = try g.fail(ast, source, ast.firstToken(field), "plural form must be a string literal or `null`", .{});
                    ok = false;
                },
            }
        }
        if (!ok) return null;
        if (forms.get(.other) == null) {
            _ = try g.fail(ast, source, ast.firstToken(node), "plural forms must include a string for `.other`", .{});
            return null;
        }
        return .{ .forms = forms, .plural = true };
    }

    fn joinKey(g: *Generator, prefix: []const u8, name: []const u8) Allocator.Error![]const u8 {
        if (prefix.len == 0) return name;
        return std.fmt.allocPrint(g.arena, "{s}.{s}", .{ prefix, name });
    }

    fn merge(g: *Generator, shape: *Shape, source: *const Source, scope: *const Scope, prefix: []const u8) Allocator.Error!bool {
        var ok = true;
        for (scope.entries.keys(), scope.entries.values()) |name, entry| {
            const key = try g.joinKey(prefix, name);
            const gop = try shape.entries.getOrPut(g.arena, name);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{
                    .source = source,
                    .line = entry.line,
                    .column = entry.column,
                    .kind = switch (entry.kind) {
                        .value => |value| .{ .value = .{ .translated = value != null } },
                        .scope => .{ .scope = try create(g.arena, Shape) },
                    },
                };
            }

            const existing = gop.value_ptr;
            switch (entry.kind) {
                .value => |value| switch (existing.kind) {
                    .value => |*info| info.translated = info.translated or value != null,
                    .scope => {
                        try g.report(.@"error", source.path, entry.line, entry.column, "'{s}' is a value here but a namespace in {s}", .{ key, existing.source.path });
                        ok = false;
                    },
                },
                .scope => |child| switch (existing.kind) {
                    .scope => |child_shape| {
                        if (!try g.merge(child_shape, source, child, key)) ok = false;
                    },
                    .value => {
                        try g.report(.@"error", source.path, entry.line, entry.column, "'{s}' is a namespace here but a value in {s}", .{ key, existing.source.path });
                        ok = false;
                    },
                },
            }
        }
        return ok;
    }

    fn collectKeys(
        g: *Generator,
        shape: *const Shape,
        prefix: []const u8,
        segments: []const []const u8,
        keys: *std.ArrayList(Key),
    ) Allocator.Error!void {
        for (shape.entries.keys(), shape.entries.values()) |name, entry| {
            const key = try g.joinKey(prefix, name);
            const key_segments = try std.mem.concat(g.arena, []const u8, &.{ segments, &.{name} });
            switch (entry.kind) {
                .value => |info| {
                    try keys.append(g.arena, .{ .name = key, .segments = key_segments });
                    if (!info.translated) {
                        try g.report(.warning, entry.source.path, entry.line, entry.column, "'{s}' has no translation in any language", .{key});
                    }
                },
                .scope => |child| try g.collectKeys(child, key, key_segments, keys),
            }
        }
    }

    fn checkPlaceholders(g: *Generator, sources: []const Source, roots: []const *Scope, keys: []const Key) Allocator.Error!void {
        const Used = struct { name: []const u8, path: []const u8 };
        for (keys) |key| {
            var used: std.ArrayList(Used) = .empty;
            for (sources, roots) |source, root| {
                const message = lookup(root, key.segments) orelse continue;
                for (message.forms.values) |form| {
                    const text = form orelse continue;
                    var i: usize = 0;
                    while (placeholder.next(text, i)) |p| : (i = p.end) {
                        for (used.items) |u| {
                            if (std.mem.eql(u8, u.name, p.name)) break;
                        } else try used.append(g.arena, .{ .name = p.name, .path = source.path });
                    }
                }
            }
            if (used.items.len == 0) continue;

            for (sources, roots) |source, root| {
                const entry = lookupEntry(root, key.segments) orelse continue;
                const message = entry.kind.value orelse continue;
                for (used.items) |u| {
                    if (message.usesPlaceholder(u.name)) continue;
                    try g.report(.warning, source.path, entry.line, entry.column, "'{s}' does not use placeholder '{{{s}}}' used in {s}", .{ key.name, u.name, u.path });
                }
            }
        }
    }

    fn checkPluralForms(g: *Generator, sources: []const Source, roots: []const *Scope, keys: []const Key) Allocator.Error!void {
        var any_plural = false;
        for (keys) |key| {
            const is_plural = for (roots) |root| {
                const message = lookup(root, key.segments) orelse continue;
                if (message.plural) break true;
            } else false;
            if (!is_plural) continue;
            any_plural = true;

            for (sources, roots) |source, root| {
                const rule = plural.ruleFor(source.language) orelse continue;
                const entry = lookupEntry(root, key.segments) orelse continue;
                const message = entry.kind.value orelse continue;
                for (std.enums.values(plural.Category)) |category| {
                    if (category == .other) continue;
                    const has_form = message.forms.get(category) != null;
                    if (!has_form and rule.integerCategories().contains(category)) {
                        try g.report(.warning, source.path, entry.line, entry.column, "'{s}' has no '{t}' form, used for counts such as {d}", .{ key.name, category, firstCount(rule, category) });
                    } else if (has_form and !rule.categories().contains(category)) {
                        try g.report(.warning, source.path, entry.line, entry.column, "'{s}' has a '{t}' form, which {s} never uses", .{ key.name, category, source.language });
                    }
                }
            }
        }
        if (!any_plural) return;
        for (sources) |source| {
            if (plural.ruleFor(source.language) == null) {
                try g.report(.warning, source.path, 0, 0, "no plural rules for '{s}', only `.other` forms will be used", .{source.language});
            }
        }
    }

    fn render(g: *Generator, sources: []const Source, roots: []const *Scope, keys: []const Key) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(g.arena, "const localizig = @import(\"localizig\");\n\npub const Language = enum {\n");
        for (sources) |source| {
            try out.print(g.arena, "    {f},\n", .{std.zig.fmtId(source.language)});
        }
        try out.appendSlice(g.arena, "};\n\npub const Key = enum {\n");
        for (keys) |key| {
            try out.print(g.arena, "    {f},\n", .{std.zig.fmtId(key.name)});
        }
        try out.appendSlice(g.arena, "};\n\npub const keys = struct {\n");
        try g.renderKeys(&out, keys, 0);
        try out.appendSlice(g.arena, "};\n\npub const Translator = localizig.Translator(Language, Key, &table);\n\npub const table: localizig.Table(Language, Key) = .init(.{\n");
        for (sources, roots) |source, root| {
            try out.print(g.arena, "    .{f} = .init(.{{\n", .{std.zig.fmtId(source.language)});
            for (keys) |key| {
                try out.print(g.arena, "        .{f} = ", .{std.zig.fmtId(key.name)});
                if (lookup(root, key.segments)) |message| {
                    if (message.plural) {
                        try out.appendSlice(g.arena, ".{");
                        for (std.enums.values(plural.Category)) |category| {
                            const form = message.forms.get(category) orelse continue;
                            try out.print(g.arena, " .{t} = \"{f}\",", .{ category, std.zig.fmtString(form) });
                        }
                        out.items.len -= 1;
                        try out.appendSlice(g.arena, " },\n");
                    } else {
                        try out.print(g.arena, ".text(\"{f}\"),\n", .{std.zig.fmtString(message.forms.get(.other).?)});
                    }
                } else {
                    try out.appendSlice(g.arena, "null,\n");
                }
            }
            try out.appendSlice(g.arena, "    }),\n");
        }
        try out.appendSlice(g.arena, "});\n\nconst @\"localizig.Key\" = Key;\n");
        return out.items;
    }

    fn renderKeys(g: *Generator, out: *std.ArrayList(u8), keys: []const Key, depth: usize) Allocator.Error!void {
        var i: usize = 0;
        while (i < keys.len) {
            const name = keys[i].segments[depth];
            try out.appendNTimes(g.arena, ' ', (depth + 1) * 4);
            if (keys[i].segments.len == depth + 1) {
                try out.print(g.arena, "pub const {f}: @\"localizig.Key\" = .{f};\n", .{ std.zig.fmtId(name), std.zig.fmtId(keys[i].name) });
                i += 1;
                continue;
            }
            var end = i + 1;
            while (end < keys.len and keys[end].segments.len > depth + 1 and
                std.mem.eql(u8, keys[end].segments[depth], name)) end += 1;
            try out.print(g.arena, "pub const {f} = struct {{\n", .{std.zig.fmtId(name)});
            try g.renderKeys(out, keys[i..end], depth + 1);
            try out.appendNTimes(g.arena, ' ', (depth + 1) * 4);
            try out.appendSlice(g.arena, "};\n");
            i = end;
        }
    }

    fn collectInsertions(
        g: *Generator,
        shape: *const Shape,
        scope: *const Scope,
        newline: []const u8,
        insertions: *std.ArrayList(Insertion),
    ) Allocator.Error!void {
        var text: std.ArrayList(u8) = .empty;
        for (shape.entries.keys(), shape.entries.values()) |name, entry| {
            if (scope.entries.get(name)) |existing| {
                switch (entry.kind) {
                    .scope => |child| try g.collectInsertions(child, existing.kind.scope, newline, insertions),
                    .value => {},
                }
            } else {
                try g.renderMissing(&text, name, entry, scope.depth, newline);
            }
        }
        if (text.items.len > 0) {
            try insertions.append(g.arena, .{ .scope = scope, .text = text.items });
        }
    }

    fn renderMissing(
        g: *Generator,
        text: *std.ArrayList(u8),
        name: []const u8,
        entry: ShapeEntry,
        depth: usize,
        newline: []const u8,
    ) Allocator.Error!void {
        try text.appendNTimes(g.arena, ' ', depth * 4);
        switch (entry.kind) {
            .value => try text.print(g.arena, "pub const {f} = null;{s}", .{ std.zig.fmtId(name), newline }),
            .scope => |child| {
                try text.print(g.arena, "pub const {f} = struct {{{s}", .{ std.zig.fmtId(name), newline });
                for (child.entries.keys(), child.entries.values()) |child_name, child_entry| {
                    try g.renderMissing(text, child_name, child_entry, depth + 1, newline);
                }
                try text.appendNTimes(g.arena, ' ', depth * 4);
                try text.print(g.arena, "}};{s}", .{newline});
            },
        }
    }

    fn applyInsertions(g: *Generator, source: *const Source, insertions: []Insertion, newline: []const u8) Allocator.Error!?[:0]const u8 {
        const text = source.text;
        const edits = try g.arena.alloc(Edit, insertions.len);
        for (insertions, edits) |insertion, *edit| {
            const scope = insertion.scope;
            if (scope.insert_before) |brace| {
                const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..brace], '\n')) |index| index + 1 else 0;
                if (std.mem.trim(u8, text[line_start..brace], " \t").len == 0) {
                    edit.* = .{ .offset = line_start, .prefix = "", .text = insertion.text, .suffix_indent = 0 };
                } else {
                    edit.* = .{ .offset = brace, .prefix = newline, .text = insertion.text, .suffix_indent = (scope.depth - 1) * 4 };
                }
            } else {
                const needs_newline = text.len > 0 and text[text.len - 1] != '\n';
                edit.* = .{ .offset = text.len, .prefix = if (needs_newline) newline else "", .text = insertion.text, .suffix_indent = 0 };
            }
        }
        std.mem.sort(Edit, edits, {}, Edit.lessThan);

        var out: std.ArrayList(u8) = .empty;
        var cursor: usize = 0;
        for (edits) |edit| {
            try out.appendSlice(g.arena, text[cursor..edit.offset]);
            try out.appendSlice(g.arena, edit.prefix);
            try out.appendSlice(g.arena, edit.text);
            try out.appendNTimes(g.arena, ' ', edit.suffix_indent);
            cursor = edit.offset;
        }
        try out.appendSlice(g.arena, text[cursor..]);
        const updated = try out.toOwnedSliceSentinel(g.arena, 0);

        const check = try Ast.parse(g.arena, updated, .{});
        if (check.errors.len > 0) {
            try g.report(.@"error", source.path, 0, 0, "could not insert missing keys without breaking the file, add them manually", .{});
            return null;
        }
        return updated;
    }
};

const Insertion = struct {
    scope: *const Scope,
    text: []const u8,
};

const Edit = struct {
    offset: usize,
    prefix: []const u8,
    text: []const u8,
    suffix_indent: usize,

    fn lessThan(_: void, a: Edit, b: Edit) bool {
        return a.offset < b.offset;
    }
};

fn create(arena: Allocator, comptime T: type) Allocator.Error!*T {
    const ptr = try arena.create(T);
    ptr.* = .{};
    return ptr;
}

fn isNull(ast: *const Ast, node: Ast.Node.Index) bool {
    return ast.nodeTag(node) == .identifier and std.mem.eql(u8, ast.tokenSlice(ast.nodeMainToken(node)), "null");
}

fn firstCount(rule: plural.Rule, category: plural.Category) u64 {
    var n: u64 = 0;
    while (rule.category(n) != category) n += if (n < 1000) 1 else 1000;
    return n;
}

fn lookup(root: *const Scope, segments: []const []const u8) ?Message {
    const entry = lookupEntry(root, segments) orelse return null;
    return entry.kind.value;
}

fn lookupEntry(root: *const Scope, segments: []const []const u8) ?Entry {
    var scope = root;
    for (segments, 0..) |segment, index| {
        const entry = scope.entries.get(segment) orelse return null;
        switch (entry.kind) {
            .value => return if (index == segments.len - 1) entry else null,
            .scope => |child| scope = child,
        }
    }
    return null;
}

fn detectNewline(text: []const u8) []const u8 {
    return if (std.mem.indexOf(u8, text, "\r\n") != null) "\r\n" else "\n";
}

pub fn generate(gpa: Allocator, sources: []const Source) Allocator.Error!Result {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    var g: Generator = .{ .arena = arena };
    const updates = try arena.alloc(?[:0]const u8, sources.len);
    @memset(updates, null);

    const output = try generateInner(&g, sources, updates);
    if (output == null) @memset(updates, null);

    return .{
        .arena = arena_state,
        .diagnostics = g.diagnostics.items,
        .output = output,
        .updates = updates,
    };
}

fn generateInner(g: *Generator, sources: []const Source, updates: []?[:0]const u8) Allocator.Error!?[]const u8 {
    if (sources.len == 0) {
        try g.report(.@"error", "", 0, 0, "no translation files found", .{});
        return null;
    }

    const roots = try g.arena.alloc(*Scope, sources.len);
    var ok = true;
    for (sources, roots) |*source, *root| {
        if (source.language.len == 0) {
            try g.report(.@"error", source.path, 0, 0, "translation file name cannot be empty", .{});
            ok = false;
            continue;
        }
        if (try g.parseFile(source)) |scope| root.* = scope else ok = false;
    }
    if (!ok) return null;

    var shape: Shape = .{};
    for (sources, roots) |*source, root| {
        if (!try g.merge(&shape, source, root, "")) ok = false;
    }
    if (!ok) return null;
    shape.sortRecursive();

    var keys: std.ArrayList(Key) = .empty;
    try g.collectKeys(&shape, "", &.{}, &keys);

    try g.checkPlaceholders(sources, roots, keys.items);
    try g.checkPluralForms(sources, roots, keys.items);
    const output = try g.render(sources, roots, keys.items);

    for (sources, roots, updates) |*source, root, *update| {
        const newline = detectNewline(source.text);
        var insertions: std.ArrayList(Insertion) = .empty;
        try g.collectInsertions(&shape, root, newline, &insertions);
        if (insertions.items.len > 0) {
            update.* = try g.applyInsertions(source, insertions.items, newline) orelse {
                ok = false;
                continue;
            };
        }
    }
    if (!ok) return null;

    return output;
}

pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    sources: []const Source,

    pub fn deinit(loaded: *Loaded) void {
        loaded.arena.deinit();
        loaded.* = undefined;
    }
};

pub fn load(gpa: Allocator, io: Io, dir: Io.Dir, dir_path: []const u8) !Loaded {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    var names: std.ArrayList([]const u8) = .empty;
    var iterator = dir.iterate();
    while (try iterator.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.eql(u8, std.fs.path.extension(entry.name), ".zig")) continue;
        try names.append(arena, try arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);

    const sources = try arena.alloc(Source, names.items.len);
    for (names.items, sources) |name, *source| {
        source.* = .{
            .language = std.fs.path.stem(name),
            .path = try std.fs.path.join(arena, &.{ dir_path, name }),
            .text = try dir.readFileAllocOptions(io, name, arena, .unlimited, .of(u8), 0),
        };
    }

    return .{ .arena = arena_state, .sources = sources };
}

const usage =
    \\usage: maketranslations [--check] <localization-dir>
    \\       maketranslations --output <file> <localization-dir>
    \\
    \\  Adds every key missing from a file as `null`.
    \\
    \\  --check          report files with missing keys without writing anything
    \\  --output <file>  write the generated Zig module to <file> (used by the build system)
    \\
;

const Mode = union(enum) {
    fill,
    check,
    output: []const u8,
};

fn usageError() noreturn {
    std.debug.print("{s}", .{usage});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var mode: Mode = .fill;
    var dir_path: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--check")) {
            if (mode != .fill) usageError();
            mode = .check;
        } else if (std.mem.eql(u8, arg, "--output")) {
            if (mode != .fill or i + 1 == args.len) usageError();
            i += 1;
            mode = .{ .output = args[i] };
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            std.debug.print("{s}", .{usage});
            return;
        } else if (dir_path == null) {
            dir_path = arg;
        } else {
            usageError();
        }
    }
    const dir = dir_path orelse usageError();

    const cwd = Io.Dir.cwd();
    var source_dir = cwd.openDir(io, dir, .{ .iterate = true }) catch |err| {
        std.debug.print("error: cannot open '{s}': {t}\n", .{ dir, err });
        std.process.exit(1);
    };
    defer source_dir.close(io);

    var loaded = try load(gpa, io, source_dir, dir);
    defer loaded.deinit();

    var result = try generate(gpa, loaded.sources);
    defer result.deinit();

    for (result.diagnostics) |diagnostic| {
        if (mode == .output and diagnostic.severity != .@"error") continue;
        if (diagnostic.line == 0) {
            std.debug.print("{s}: {t}: {s}\n", .{ if (diagnostic.path.len > 0) diagnostic.path else dir, diagnostic.severity, diagnostic.message });
        } else {
            std.debug.print("{s}:{d}:{d}: {t}: {s}\n", .{ diagnostic.path, diagnostic.line, diagnostic.column, diagnostic.severity, diagnostic.message });
        }
    }
    if (result.hasErrors()) std.process.exit(1);

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    switch (mode) {
        .output => |output_path| {
            if (std.fs.path.dirname(output_path)) |parent| try cwd.createDirPath(io, parent);
            try cwd.writeFile(io, .{ .sub_path = output_path, .data = result.output.? });
        },
        .check => {
            var missing = false;
            for (loaded.sources, result.updates) |source, update| {
                if (update != null) {
                    std.debug.print("{s}: missing keys\n", .{source.path});
                    missing = true;
                }
            }
            if (missing) {
                std.debug.print("run maketranslations to add them\n", .{});
                std.process.exit(1);
            }
            try stdout.writeAll("translations are up to date\n");
        },
        .fill => {
            var changed = false;
            for (loaded.sources, result.updates) |source, update| {
                const text = update orelse continue;
                try cwd.writeFile(io, .{ .sub_path = source.path, .data = text });
                try stdout.print("added missing keys to {s}\n", .{source.path});
                changed = true;
            }
            if (!changed) try stdout.writeAll("translations are up to date\n");
        },
    }
    try stdout.flush();
}

const testing = std.testing;

fn expectGenerate(sources: []const Source) !Result {
    return generate(testing.allocator, sources);
}

fn expectDiagnostic(result: Result, severity: Diagnostic.Severity, path: []const u8, line: usize, message: []const u8) !void {
    for (result.diagnostics) |diagnostic| {
        if (diagnostic.severity == severity and
            std.mem.eql(u8, diagnostic.path, path) and
            diagnostic.line == line and
            std.mem.eql(u8, diagnostic.message, message)) return;
    }
    std.debug.print("diagnostic not found: {s}:{d}: {t}: {s}\nactual:\n", .{ path, line, severity, message });
    for (result.diagnostics) |diagnostic| {
        std.debug.print("  {s}:{d}: {t}: {s}\n", .{ diagnostic.path, diagnostic.line, diagnostic.severity, diagnostic.message });
    }
    return error.TestExpectedDiagnostic;
}

test "generates languages, keys and table from all files" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\pub const greeting = "Hello";
        \\pub const home = struct {
        \\    pub const title = "Home";
        \\};
        \\
        },
        .{ .language = "pt-BR", .path = "pt-BR.zig", .text =
        \\pub const greeting = "Olá";
        \\pub const home = struct {
        \\    pub const title = "Início";
        \\};
        \\
        },
    });
    defer result.deinit();

    try testing.expectEqual(0, result.diagnostics.len);
    try testing.expectEqualStrings(
        \\const localizig = @import("localizig");
        \\
        \\pub const Language = enum {
        \\    en,
        \\    @"pt-BR",
        \\};
        \\
        \\pub const Key = enum {
        \\    greeting,
        \\    @"home.title",
        \\};
        \\
        \\pub const keys = struct {
        \\    pub const greeting: @"localizig.Key" = .greeting;
        \\    pub const home = struct {
        \\        pub const title: @"localizig.Key" = .@"home.title";
        \\    };
        \\};
        \\
        \\pub const Translator = localizig.Translator(Language, Key, &table);
        \\
        \\pub const table: localizig.Table(Language, Key) = .init(.{
        \\    .en = .init(.{
        \\        .greeting = .text("Hello"),
        \\        .@"home.title" = .text("Home"),
        \\    }),
        \\    .@"pt-BR" = .init(.{
        \\        .greeting = .text("Olá"),
        \\        .@"home.title" = .text("Início"),
        \\    }),
        \\});
        \\
        \\const @"localizig.Key" = Key;
        \\
    , result.output.?);
    try testing.expectEqual(null, result.updates[0]);
    try testing.expectEqual(null, result.updates[1]);
}

test "keys are the sorted union of all files" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const b = \"B\";\npub const a = \"A\";\n" },
        .{ .language = "es", .path = "es.zig", .text = "pub const c = \"C\";\npub const a = null;\n" },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    const output = result.output.?;
    try testing.expect(std.mem.indexOf(u8, output, "pub const Key = enum {\n    a,\n    b,\n    c,\n};") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".en = .init(.{\n        .a = .text(\"A\"),\n        .b = .text(\"B\"),\n        .c = null,\n") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".es = .init(.{\n        .a = null,\n        .b = null,\n        .c = .text(\"C\"),\n") != null);
}

test "missing keys are added as null" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\pub const greeting = "Hello";
        \\pub const farewell = "Bye";
        \\pub const home = struct {
        \\    pub const title = "Home";
        \\    pub const subtitle = "Welcome";
        \\};
        \\pub const menu = struct {
        \\    pub const open = "Open";
        \\    pub const file = struct {
        \\        pub const save = "Save";
        \\    };
        \\};
        \\
        },
        .{ .language = "pt-BR", .path = "pt-BR.zig", .text =
        \\pub const greeting = "Olá";
        \\pub const home = struct {
        \\    pub const title = "Início";
        \\};
        \\
        },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    try testing.expectEqual(null, result.updates[0]);
    try testing.expectEqualStrings(
        \\pub const greeting = "Olá";
        \\pub const home = struct {
        \\    pub const title = "Início";
        \\    pub const subtitle = null;
        \\};
        \\pub const farewell = null;
        \\pub const menu = struct {
        \\    pub const file = struct {
        \\        pub const save = null;
        \\    };
        \\    pub const open = null;
        \\};
        \\
    , result.updates[1].?);
}

test "missing keys are added to empty and single line structs" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const a = struct {\n    pub const x = \"X\";\n};\npub const b = struct {\n    pub const y = \"Y\";\n};\npub const c = \"C\";" },
        .{ .language = "es", .path = "es.zig", .text = "pub const a = struct {};\npub const b = struct {\n};" },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    try testing.expectEqualStrings(
        "pub const a = struct {\n    pub const x = null;\n};\npub const b = struct {\n    pub const y = null;\n};\npub const c = null;\n",
        result.updates[1].?,
    );
    try testing.expectEqual(null, result.updates[0]);
}

test "missing keys keep CRLF line endings" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const a = \"A\";\r\npub const b = \"B\";\r\n" },
        .{ .language = "es", .path = "es.zig", .text = "pub const a = \"A\";\r\n" },
    });
    defer result.deinit();

    try testing.expectEqualStrings("pub const a = \"A\";\r\npub const b = null;\r\n", result.updates[1].?);
}

test "missing keys preserve comments and formatting" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const a = \"A\";\npub const b = \"B\";\n" },
        .{ .language = "es", .path = "es.zig", .text = "// saludos\npub const a   =   \"A\"; // primero\n" },
    });
    defer result.deinit();

    try testing.expectEqualStrings("// saludos\npub const a   =   \"A\"; // primero\npub const b = null;\n", result.updates[1].?);
}

test "values support escapes, multiline strings and quoted names" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\pub const quote = "say \"hi\"\n";
        \\pub const poem =
        \\    \\roses
        \\    \\violets
        \\;
        \\pub const @"type" = "Type";
        \\pub const @"with space" = "Space";
        \\
        },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    const output = result.output.?;
    try testing.expect(std.mem.indexOf(u8, output, ".quote = .text(\"say \\\"hi\\\"\\n\"),") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".poem = .text(\"roses\\nviolets\"),") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".@\"type\" = .text(\"Type\"),") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".@\"with space\" = .text(\"Space\"),") != null);
}

test "keys without any translation produce a warning" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const a = \"A\";\npub const b = null;\n" },
        .{ .language = "es", .path = "es.zig", .text = "pub const a = null;\npub const b = null;\n" },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    try testing.expect(result.output != null);
    try testing.expectEqual(1, result.diagnostics.len);
    try expectDiagnostic(result, .warning, "en.zig", 2, "'b' has no translation in any language");
}

test "placeholders missing from a language produce a warning" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const welcome = \"Hi {name}, {count} new\";\npub const plain = \"{} {1}\";\n" },
        .{ .language = "es", .path = "es.zig", .text = "pub const welcome = \"Hola {nombre}, {count} {count}\";\npub const plain = \"x\";\n" },
        .{ .language = "fr", .path = "fr.zig", .text = "pub const welcome = null;\npub const plain = null;\n" },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    try testing.expect(result.output != null);
    try testing.expectEqual(2, result.diagnostics.len);
    try expectDiagnostic(result, .warning, "en.zig", 1, "'welcome' does not use placeholder '{nombre}' used in es.zig");
    try expectDiagnostic(result, .warning, "es.zig", 1, "'welcome' does not use placeholder '{name}' used in en.zig");
}

test "plural forms are rendered in category order" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\pub const messages = .{
        \\    .other = "{count} messages",
        \\    .one =
        \\    \\one
        \\    \\message
        \\    ,
        \\};
        \\pub const files = .{ .zero = null, .one = "1 file", .other = "{count} files" };
        \\
        },
    });
    defer result.deinit();

    try testing.expectEqual(0, result.diagnostics.len);
    const output = result.output.?;
    try testing.expect(std.mem.indexOf(u8, output, ".messages = .{ .one = \"one\\nmessage\", .other = \"{count} messages\" },\n") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".files = .{ .one = \"1 file\", .other = \"{count} files\" },\n") != null);
}

test "invalid plural forms are errors" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\pub const a = .{ .single = "x", .other = "y" };
        \\pub const b = .{ .one = "x", .one = "y", .other = "z" };
        \\pub const c = .{ .one = "x" };
        \\pub const d = .{ .one = 1, .other = "y" };
        \\pub const e = .{};
        \\pub const f = .{ .one = "x", .other = null };
        \\
        },
    });
    defer result.deinit();

    try testing.expectEqual(null, result.output);
    try expectDiagnostic(result, .@"error", "en.zig", 1, "'single' is not a plural category, expected zero, one, two, few, many or other");
    try expectDiagnostic(result, .@"error", "en.zig", 2, "duplicate plural form 'one'");
    try expectDiagnostic(result, .@"error", "en.zig", 3, "plural forms must include a string for `.other`");
    try expectDiagnostic(result, .@"error", "en.zig", 4, "plural form must be a string literal or `null`");
    try expectDiagnostic(result, .@"error", "en.zig", 5, "plural forms must include a string for `.other`");
    try expectDiagnostic(result, .@"error", "en.zig", 6, "plural forms must include a string for `.other`");
}

test "plural forms a language needs or never uses produce warnings" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const n = .{ .one = \"1\", .few = \"few\", .other = \"n\" };\n" },
        .{ .language = "ru", .path = "ru.zig", .text = "pub const n = .{ .one = \"1\", .other = \"n\" };\n" },
        .{ .language = "fr", .path = "fr.zig", .text = "pub const n = \"n\";\n" },
        .{ .language = "ja", .path = "ja.zig", .text = "pub const n = \"n\";\n" },
        .{ .language = "tlh", .path = "tlh.zig", .text = "pub const n = \"n\";\n" },
    });
    defer result.deinit();

    try testing.expect(!result.hasErrors());
    try expectDiagnostic(result, .warning, "en.zig", 1, "'n' has a 'few' form, which en never uses");
    try expectDiagnostic(result, .warning, "ru.zig", 1, "'n' has no 'few' form, used for counts such as 2");
    try expectDiagnostic(result, .warning, "ru.zig", 1, "'n' has no 'many' form, used for counts such as 0");
    try expectDiagnostic(result, .warning, "fr.zig", 1, "'n' has no 'one' form, used for counts such as 0");
    try expectDiagnostic(result, .warning, "fr.zig", 1, "'n' has no 'many' form, used for counts such as 1000000");
    try expectDiagnostic(result, .warning, "tlh.zig", 0, "no plural rules for 'tlh', only `.other` forms will be used");
    try testing.expectEqual(6, result.diagnostics.len);
}

test "languages without plural rules are only reported when a key is plural" {
    var result = try expectGenerate(&.{
        .{ .language = "tlh", .path = "tlh.zig", .text = "pub const n = \"n\";\n" },
    });
    defer result.deinit();

    try testing.expectEqual(0, result.diagnostics.len);
}

test "placeholders are compared across plural forms" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const n = .{ .one = \"one item\", .other = \"{count} items\" };\n" },
        .{ .language = "de", .path = "de.zig", .text = "pub const n = .{ .one = \"ein {cosa}\", .other = \"{count} cosas\" };\n" },
    });
    defer result.deinit();

    try testing.expectEqual(1, result.diagnostics.len);
    try expectDiagnostic(result, .warning, "en.zig", 1, "'n' does not use placeholder '{cosa}' used in de.zig");
}

test "value and namespace conflicts are errors" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const home = \"Home\";\n" },
        .{ .language = "es", .path = "es.zig", .text = "pub const home = struct {\n    pub const title = \"Inicio\";\n};\n" },
    });
    defer result.deinit();

    try testing.expect(result.hasErrors());
    try testing.expectEqual(null, result.output);
    try testing.expectEqual(null, result.updates[0]);
    try expectDiagnostic(result, .@"error", "es.zig", 1, "'home' is a namespace here but a value in en.zig");
}

test "invalid declarations are errors" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text =
        \\const private = "x";
        \\pub var mutable = "x";
        \\pub const typed: []const u8 = "x";
        \\pub const number = 1;
        \\pub const @"a.b" = "x";
        \\pub const dup = "x";
        \\pub const dup = "y";
        \\pub const tagged = enum { a };
        \\pub fn f() void {}
        \\
        },
    });
    defer result.deinit();

    try testing.expectEqual(null, result.output);
    const declaration = "only `pub const name = value;` declarations are allowed";
    const value_kind = "value must be a string literal, `null`, plural forms `.{ .one = ..., .other = ... }` or `struct { ... }`";
    try expectDiagnostic(result, .@"error", "en.zig", 1, declaration);
    try expectDiagnostic(result, .@"error", "en.zig", 2, declaration);
    try expectDiagnostic(result, .@"error", "en.zig", 3, declaration);
    try expectDiagnostic(result, .@"error", "en.zig", 4, value_kind);
    try expectDiagnostic(result, .@"error", "en.zig", 5, "key 'a.b' cannot contain '.', use a nested struct instead");
    try expectDiagnostic(result, .@"error", "en.zig", 7, "duplicate key 'dup'");
    try expectDiagnostic(result, .@"error", "en.zig", 8, value_kind);
    try expectDiagnostic(result, .@"error", "en.zig", 9, declaration);
}

test "syntax errors are reported" {
    var result = try expectGenerate(&.{
        .{ .language = "en", .path = "en.zig", .text = "pub const a = \"A\"\n" },
    });
    defer result.deinit();

    try testing.expect(result.hasErrors());
    try testing.expectEqual(null, result.output);
}

test "no files is an error" {
    var result = try expectGenerate(&.{});
    defer result.deinit();

    try testing.expect(result.hasErrors());
}

test "generate does not leak when allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var result = try generate(allocator, &.{
                .{ .language = "en", .path = "en.zig", .text = "pub const a = \"A\";\npub const n = struct {\n    pub const b = \"B\";\n};\n" },
                .{ .language = "es", .path = "es.zig", .text = "pub const a = null;\n" },
            });
            result.deinit();
        }
    }.run, .{});
}

test "load reads sorted zig files from a directory" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "pt-BR.zig", .data = "pub const a = \"A\";\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "en.zig", .data = "pub const a = \"A\";\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "notes.txt", .data = "ignored" });

    var loaded = try load(testing.allocator, testing.io, tmp.dir, "localization");
    defer loaded.deinit();

    try testing.expectEqual(2, loaded.sources.len);
    try testing.expectEqualStrings("en", loaded.sources[0].language);
    try testing.expectEqualStrings("pt-BR", loaded.sources[1].language);
    try testing.expectEqualStrings("pub const a = \"A\";\n", loaded.sources[1].text);
    try testing.expect(std.mem.endsWith(u8, loaded.sources[0].path, "en.zig"));
}
