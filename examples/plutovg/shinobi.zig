/// MIT License
///
/// Copyright (c) 2026 Mitchell Davis
///
/// Permission is hereby granted, free of charge, to any person obtaining a copy
/// of this software and associated documentation files (the "Software"), to deal
/// in the Software without restriction, including without limitation the rights
/// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
/// copies of the Software, and to permit persons to whom the Software is
/// furnished to do so, subject to the following conditions:
///
/// The above copyright notice and this permission notice shall be included in all
/// copies or substantial portions of the Software.
///
/// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
/// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
/// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
/// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
/// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
/// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
/// SOFTWARE.
const builtin = @import("builtin");
const std = @import("std");

//
// Public
//

/// The current version of this library.
pub const version = struct {
    pub const major: u8 = 0;
    pub const minor: u8 = 2;
    pub const revision: u8 = 0;

    pub fn toString() []const u8 {
        return std.fmt.comptimePrint("{}.{}.{}", .{
            major,
            minor,
            revision,
        });
    }
};

/// Controls how the detail level of logs produced by this library.
pub const Verbosity = enum {
    none,
    minimal,
    verbose,

    pub fn fromString(value: []const u8) Verbosity {
        if (std.mem.eql(u8, value, "none")) {
            return .none;
        }

        if (std.mem.eql(u8, value, "minimal")) {
            return .minimal;
        }

        if (std.mem.eql(u8, value, "verbose")) {
            return .verbose;
        }

        return .minimal;
    }
};

/// List of options to control the generator.
pub const Options = struct {
    /// Prints the summary of what has been parsed.
    print_summary: bool = false,

    /// The target to add modules/executables to the build graph with.
    target: ?std.Build.ResolvedTarget = null,

    /// The configuration used to generate a 'build.ninja' file if the generator
    /// is given a directory path and the directory contains a 'CMakeLists.txt' file.
    configuration: std.builtin.OptimizeMode = .ReleaseFast,

    /// Path containing the cmake binary.
    cmake_bin_path: ?[]const u8 = null,

    /// List of definitions to be passed into the native generator.
    /// This container will own any memory given to it. User should use the
    /// 'addDefinition' function to populate this field.
    definitions: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// How detailed the logs should be.
    verbosity: Verbosity = .minimal,

    /// Cleans up owned memory by this struct.
    pub fn deinit(self: *Options, allocator: std.mem.Allocator) void {
        var it = self.definitions.iterator();
        while (it.next()) |item| {
            allocator.free(item.key_ptr.*);
            allocator.free(item.value_ptr.*);
        }
        self.definitions.deinit(allocator);
    }

    /// Adds a definition.
    pub fn addDefinition(
        self: *Options,
        allocator: std.mem.Allocator,
        key: []const u8,
        value: []const u8,
    ) !void {
        try self.definitions.put(
            allocator,
            try allocator.dupe(u8, key),
            try allocator.dupe(u8, value),
        );
    }
};

/// Returns the list of libraries and executables that have been added through
/// the parsed ninja file. The string names are owned by this struct and must
/// have 'deinit' called on the library.
pub const Result = struct {
    /// List of libraries by artifact name.
    libraries: std.StringHashMapUnmanaged(*std.Build.Step.Compile) = .empty,

    /// List of executables by artifact name.
    exes: std.StringHashMapUnmanaged(*std.Build.Step.Compile) = .empty,

    /// Cleans up owned memory by this struct.
    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        deinitSteps(allocator, &self.libraries);
        deinitSteps(allocator, &self.exes);
    }

    fn deinitSteps(
        allocator: std.mem.Allocator,
        steps: *std.StringHashMapUnmanaged(*std.Build.Step.Compile),
    ) void {
        var it = steps.iterator();
        while (it.next()) |step| {
            allocator.free(step.key_ptr.*);
        }
        steps.deinit(allocator);
    }
};

/// Function to be used by a project's build system. Gathers all artifacts parsed
/// from the ninja file and returns map of libraries and executables by name. Caller
/// owns the memory returned by the Result struct.
pub fn addDirectory(b: *std.Build, path: []const u8, options: *Options) !Result {
    Log.verbosity = options.verbosity;

    const generator = Generator{};
    return try generator.add(b, path, options);
}

/// Function to be used from a runtime application.
pub fn generate(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    options: *Options,
) !void {
    Log.verbosity = options.verbosity;

    const generator = Generator{};
    try generator.generate(allocator, io, path, options);
}

//
// Private
//

/// Represents a shorter name for reusable strings.
const Variable = struct {
    name: []const u8,
    value: []const u8,

    fn init(name: []const u8, value: []const u8) Variable {
        return .{ .name = name, .value = value };
    }

    fn deinit(self: Variable, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        allocator.free(self.value);
    }
};

/// Defines a short name for a command line.
const Rule = struct {
    name: []const u8,
    variables: std.StringHashMapUnmanaged(Variable),

    fn init(name: []const u8) Rule {
        return .{
            .name = name,
            .variables = .empty,
        };
    }

    fn deinit(self: *Rule, allocator: std.mem.Allocator) void {
        allocator.free(self.name);

        var it = self.variables.valueIterator();
        while (it.next()) |variable| {
            variable.deinit(allocator);
        }
        self.variables.deinit(allocator);
    }
};

/// Contains the relationship between input and output files.
const Build = struct {
    inputs: std.ArrayListUnmanaged([]const u8),
    outputs: std.ArrayListUnmanaged([]const u8),
    variables: std.StringHashMapUnmanaged(Variable),
    rule: ?[]const u8,

    fn init() Build {
        return .{
            .inputs = .empty,
            .outputs = .empty,
            .variables = .empty,
            .rule = null,
        };
    }

    fn deinit(self: *Build, allocator: std.mem.Allocator) void {
        for (self.inputs.items) |input| {
            allocator.free(input);
        }

        for (self.outputs.items) |output| {
            allocator.free(output);
        }

        self.inputs.deinit(allocator);
        self.outputs.deinit(allocator);

        if (self.rule) |rule| {
            allocator.free(rule);
        }

        var it = self.variables.valueIterator();
        while (it.next()) |variable| {
            variable.deinit(allocator);
        }
        self.variables.deinit(allocator);
    }
};

/// Represents a single output generated by a list of inputs.
const Artifact = struct {
    /// The type of artifact
    pub const Type = enum {
        object,
        library,
        shared_library,
        executable,
        other,
    };

    /// List of artifacts
    pub const Collection = struct {
        list: std.ArrayListUnmanaged(Artifact) = .empty,

        fn deinit(self: *Collection, allocator: std.mem.Allocator) void {
            for (self.list.items) |*artifact| {
                artifact.deinit(allocator);
            }

            self.list.deinit(allocator);
        }

        fn add(self: *Collection, allocator: std.mem.Allocator, artifact: Artifact) !void {
            try self.list.append(allocator, artifact);
        }

        fn getByOutput(self: Collection, output: []const u8) ?Artifact {
            for (self.list.items) |artifact| {
                for (artifact.outputs.items) |item| {
                    if (std.mem.eql(u8, item, output)) {
                        return artifact;
                    }
                }
            }

            return null;
        }
    };

    output_type: Type = .object,
    inputs: std.ArrayListUnmanaged([]const u8) = .empty,
    outputs: std.ArrayListUnmanaged([]const u8) = .empty,
    flags: std.StringArrayHashMapUnmanaged(void) = .empty,

    fn deinit(self: *Artifact, allocator: std.mem.Allocator) void {
        self.inputs.deinit(allocator);
        self.outputs.deinit(allocator);

        var flags = self.flags.iterator();
        while (flags.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        self.flags.deinit(allocator);
    }

    fn getOutputName(self: Artifact) []const u8 {
        if (self.outputs.items.len == 0) return switch (self.output_type) {
            .executable => "exe",
            .library => "library",
            .shared_library => "shared_library",
            .object => "object",
            .other => "other",
        };

        const stem = std.fs.path.stem(self.outputs.items[0]);
        if (std.mem.startsWith(u8, stem, "lib")) {
            return stem[3..];
        }

        return stem;
    }

    /// Caller owns the returned string.
    fn getValidOutputName(self: Artifact, allocator: std.mem.Allocator) ![]const u8 {
        const result = self.getOutputName();
        return try sanitizeName(allocator, result);
    }

    fn hasSameOutputs(self: Artifact, value: Artifact) bool {
        if (self.outputs.items.len != value.outputs.items.len) return false;

        for (0..self.outputs.items.len) |i| {
            if (!std.mem.eql(u8, self.outputs.items[i], value.outputs.items[i])) {
                return false;
            }
        }

        return true;
    }

    fn hasSameFlags(self: Artifact, value: Artifact) bool {
        if (self.flags.count() != value.flags.count()) return false;

        var it = self.flags.iterator();
        while (it.next()) |entry| {
            if (!value.flags.contains(entry.key_ptr.*)) {
                return false;
            }
        }

        return true;
    }

    fn isLibrary(self: Artifact) bool {
        return switch (self.output_type) {
            .library, .shared_library => true,
            else => false,
        };
    }
};

/// Struct to analyze a buffer stream to be parsed into tokens.
const Lexer = struct {
    /// List of possible tokens that can be lexed from a stream.
    const Token = struct {
        pub const Type = enum {
            build,
            rule,
            ident,
            equals,
            new_line,
            indent,
            colon,
            comment,
            include,
            subninja,
        };

        token_type: Type,
        data: []const u8,

        pub fn deinit(self: Token, allocator: std.mem.Allocator) void {
            allocator.free(self.data);
        }

        fn init(token_type: Type, data: []const u8) Token {
            return .{ .token_type = token_type, .data = data };
        }
    };

    /// Stores the buffer from where the lexer pulls bytes from.
    const Source = union(enum) {
        stream: std.Io.Reader,
        file: struct {
            handle: std.Io.File,
            buffer: []u8,
            reader: std.Io.File.Reader,
            path: []const u8,
        },

        fn initStream(stream: []const u8) Source {
            return .{ .stream = .fixed(stream) };
        }

        fn initFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Source {
            const handle = if (std.fs.path.isAbsolute(path))
                try std.Io.Dir.openFileAbsolute(io, path, .{})
            else
                try std.Io.Dir.cwd().openFile(io, path, .{});

            const buffer = try allocator.alloc(u8, 1024);
            const reader = handle.reader(io, buffer);

            return .{
                .file = .{
                    .handle = handle,
                    .buffer = buffer,
                    .reader = reader,
                    .path = try allocator.dupe(u8, path),
                },
            };
        }

        fn deinit(self: *Source, allocator: std.mem.Allocator, io: std.Io) void {
            switch (self.*) {
                .stream => {},
                .file => |file| {
                    file.handle.close(io);
                    allocator.free(file.buffer);
                    allocator.free(file.path);
                },
            }
        }

        fn peekByte(self: *Source) !u8 {
            switch (self.*) {
                .stream => |*reader| {
                    return reader.peekByte();
                },
                .file => |*file| {
                    return file.reader.interface.peekByte();
                },
            }
        }

        fn toss(self: *Source, n: usize) void {
            switch (self.*) {
                .stream => |*reader| {
                    reader.toss(n);
                },
                .file => |*file| {
                    file.reader.interface.toss(n);
                },
            }
        }
    };

    source: Source,
    token: std.ArrayListUnmanaged(u8) = .empty,
    start_of_line: bool = true,

    fn initStream(stream: []const u8) Lexer {
        return .{
            .source = .initStream(stream),
        };
    }

    fn initFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Lexer {
        return .{
            .source = try .initFile(allocator, io, path),
        };
    }

    fn deinit(self: *Lexer, allocator: std.mem.Allocator, io: std.Io) void {
        self.token.deinit(allocator);
        self.source.deinit(allocator, io);
    }

    fn nextToken(self: *Lexer, allocator: std.mem.Allocator) !?Token {
        self.token.clearRetainingCapacity();

        var is_escaped = false;
        var found_token = false;
        outer: while (true) : (self.source.toss(1)) {
            const ch = self.source.peekByte() catch |err| {
                if (err == error.EndOfStream) {
                    break :outer;
                }

                return err;
            };

            switch (ch) {
                ' ', '\t' => {
                    if (is_escaped) {
                        is_escaped = false;
                        try self.token.append(allocator, ch);
                        continue;
                    }

                    // This is an indentation
                    if (self.start_of_line) {
                        self.start_of_line = false;
                        while (true) {
                            const space = self.source.peekByte() catch |err| {
                                if (err == error.EndOfStream) {
                                    break;
                                }

                                return err;
                            };

                            if (space != ' ' and space != '\t') {
                                return .init(.indent, "");
                            }

                            self.source.toss(1);
                        }
                    }

                    if (!found_token) {
                        continue;
                    } else {
                        break :outer;
                    }
                },
                '\r' => {
                    continue;
                },
                '\n', ':' => {
                    if (is_escaped) {
                        is_escaped = false;

                        if (ch == ':') {
                            try self.token.append(allocator, ch);
                        }
                    } else {
                        if (!found_token) {
                            found_token = true;
                            try self.token.append(allocator, ch);
                            self.source.toss(1);
                        }

                        break :outer;
                    }
                },
                '#' => {
                    try self.token.append(allocator, ch);

                    if (self.start_of_line) {
                        self.source.toss(1);

                        while (true) {
                            const next = self.source.peekByte() catch |err| {
                                if (err == error.EndOfStream) {
                                    break :outer;
                                }

                                return err;
                            };

                            if (next != '\n') {
                                try self.token.append(allocator, next);
                                self.source.toss(1);
                            } else {
                                break :outer;
                            }
                        }
                    }
                },
                '$' => {
                    self.start_of_line = false;
                    found_token = true;
                    is_escaped = true;
                    try self.token.append(allocator, ch);
                },
                else => {
                    self.start_of_line = false;
                    found_token = true;
                    is_escaped = false;
                    try self.token.append(allocator, ch);
                },
            }
        }

        const slice = try self.token.toOwnedSlice(allocator);

        if (std.mem.eql(u8, slice, "build")) {
            return .init(.build, slice);
        } else if (std.mem.eql(u8, slice, "rule")) {
            return .init(.rule, slice);
        } else if (std.mem.eql(u8, slice, "=")) {
            return .init(.equals, slice);
        } else if (std.mem.eql(u8, slice, "\n")) {
            self.start_of_line = true;
            return .init(.new_line, slice);
        } else if (std.mem.eql(u8, slice, ":")) {
            return .init(.colon, slice);
        } else if (std.mem.eql(u8, slice, "include")) {
            return .init(.include, slice);
        } else if (std.mem.eql(u8, slice, "subninja")) {
            return .init(.subninja, slice);
        } else if (std.mem.startsWith(u8, slice, "#")) {
            return .init(.comment, slice);
        } else if (slice.len > 0) {
            return .init(.ident, slice);
        }

        return null;
    }

    fn getPath(self: Lexer) ?[]const u8 {
        return switch (self.source) {
            .stream => null,
            .file => |file| file.path,
        };
    }
};

/// Parses a stream or file into tokens so they can be destructured to create a 'build.zig' file.
const Parser = struct {
    pub const Error = error{
        InvalidRule,
        InvalidInclude,
        InvalidSubNinja,
    };

    lexer: Lexer,
    variables: std.StringHashMapUnmanaged(Variable) = .empty,
    rules: std.StringHashMapUnmanaged(Rule) = .empty,
    builds: std.ArrayListUnmanaged(Build) = .empty,
    children: std.ArrayListUnmanaged(Parser) = .empty,
    parent: ?*const Parser = null,

    fn initStream(stream: []const u8) Parser {
        return .{
            .lexer = .initStream(stream),
        };
    }

    fn initFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Parser {
        return .{
            .lexer = try .initFile(allocator, io, path),
        };
    }

    fn deinit(self: *Parser, allocator: std.mem.Allocator, io: std.Io) void {
        for (self.children.items) |*child| {
            child.deinit(allocator, io);
        }
        self.children.deinit(allocator);

        {
            var it = self.variables.valueIterator();
            while (it.next()) |variable| {
                variable.deinit(allocator);
            }
            self.variables.deinit(allocator);
        }

        {
            var it = self.rules.valueIterator();
            while (it.next()) |rule| {
                rule.deinit(allocator);
            }
            self.rules.deinit(allocator);
        }

        for (self.builds.items) |*build| {
            build.deinit(allocator);
        }
        self.builds.deinit(allocator);

        self.lexer.deinit(allocator, io);
    }

    fn begin(self: *Parser, allocator: std.mem.Allocator, io: std.Io) anyerror!void {
        var last_token: ?Lexer.Token = null;
        defer if (last_token) |token| token.deinit(allocator);

        while (try self.lexer.nextToken(allocator)) |token| {
            switch (token.token_type) {
                .equals => {
                    const last = last_token orelse unreachable;
                    const variable = try self.parseVariable(allocator, last);

                    if (self.variables.fetchRemove(variable.name)) |removed| {
                        removed.value.deinit(allocator);
                    }

                    try self.variables.put(allocator, variable.name, variable);
                },
                .rule => {
                    const rule = try self.parseRule(allocator);

                    var to_remove = self.rules.fetchRemove(rule.name);
                    if (to_remove) |*remove| {
                        remove.value.deinit(allocator);
                    }

                    try self.rules.put(allocator, rule.name, rule);
                },
                .build => {
                    const build = try self.parseBuild(allocator);
                    try self.builds.append(allocator, build);
                },
                .include => {
                    try self.parseInclude(allocator, io);
                },
                .subninja => {
                    try self.parseSubNinja(allocator, io);
                },
                else => {},
            }

            if (last_token) |last| last.deinit(allocator);
            last_token = token;
        }
    }

    fn printSummary(self: Parser) void {
        {
            std.log.info("Variables: {}", .{self.variables.count()});

            var it = self.variables.valueIterator();
            while (it.next()) |variable| {
                std.log.info("   {s} = {s}", .{ variable.name, variable.value });
            }
        }

        {
            std.log.info("Rules: {}", .{self.rules.count()});
            var it = self.rules.valueIterator();
            while (it.next()) |rule| {
                std.log.info("   {s} has {} variables", .{ rule.name, rule.variables.count() });

                var variables = rule.variables.valueIterator();
                while (variables.next()) |variable| {
                    std.log.info("      {s} = {s}", .{ variable.name, variable.value });
                }
            }
        }

        {
            std.log.info("Builds: {}", .{self.builds.items.len});
            for (self.builds.items, 0..) |build, index| {
                std.log.info("   === {} ===", .{index});
                std.log.info("   inputs: {}", .{build.inputs.items.len});
                for (build.inputs.items) |input| {
                    std.log.info("      {s}", .{input});
                }

                std.log.info("   outputs: {}", .{build.outputs.items.len});
                for (build.outputs.items) |output| {
                    std.log.info("      {s}", .{output});
                }

                if (build.rule) |rule| {
                    std.log.info("   Rule: {s}", .{rule});
                }

                std.log.info("   variables: {}", .{build.variables.count()});
                var variables = build.variables.valueIterator();
                while (variables.next()) |variable| {
                    std.log.info("      {s} = {s}", .{ variable.name, variable.value });
                }
            }
        }
    }

    fn parseVariable(self: *Parser, allocator: std.mem.Allocator, name_token: Lexer.Token) !Variable {
        var value = std.ArrayListUnmanaged(u8).empty;

        var single_token = false;
        while (try self.lexer.nextToken(allocator)) |token| {
            defer token.deinit(allocator);

            switch (token.token_type) {
                .ident, .build => {
                    if (value.items.len > 0 and !single_token) {
                        try value.append(allocator, ' ');
                    }

                    try value.appendSlice(allocator, token.data);
                    single_token = false;
                },
                // ':' token is not escaped in variables. Add these tokens and mark
                // identifier as a single token.
                .colon => {
                    try value.appendSlice(allocator, token.data);
                    single_token = true;
                },
                else => break,
            }
        }

        return .init(
            try allocator.dupe(u8, name_token.data),
            try value.toOwnedSlice(allocator),
        );
    }

    fn parseVariableBlock(
        self: *Parser,
        allocator: std.mem.Allocator,
        variables: *std.StringHashMapUnmanaged(Variable),
    ) !void {
        var last_token: ?Lexer.Token = null;
        defer if (last_token) |token| token.deinit(allocator);

        var parsing_variable = false;
        outer: while (try self.lexer.nextToken(allocator)) |token| {
            switch (token.token_type) {
                .equals => {
                    const last = last_token orelse return Error.InvalidRule;
                    const variable = try self.parseVariable(allocator, last);

                    if (variables.fetchRemove(variable.name)) |removed| {
                        removed.value.deinit(allocator);
                    }

                    try variables.put(allocator, variable.name, variable);
                    // The 'parseVariable' function will eat the '\n' token so need to mark
                    // flag as false.
                    parsing_variable = false;
                },
                .indent => {
                    parsing_variable = true;
                },
                .new_line => {
                    if (!parsing_variable) {
                        token.deinit(allocator);
                        break :outer;
                    } else {
                        parsing_variable = false;
                    }
                },
                else => {},
            }

            if (last_token) |last| last.deinit(allocator);
            last_token = token;
        }
    }

    fn parseRule(self: *Parser, allocator: std.mem.Allocator) !Rule {
        const name = try self.lexer.nextToken(allocator) orelse return Error.InvalidRule;
        defer name.deinit(allocator);
        if (name.token_type != .ident) return Error.InvalidRule;

        var rule = Rule.init(try allocator.dupe(u8, name.data));
        errdefer rule.deinit(allocator);

        const new_line = try self.lexer.nextToken(allocator) orelse return Error.InvalidRule;
        defer new_line.deinit(allocator);
        if (new_line.token_type != .new_line) return Error.InvalidRule;

        try self.parseVariableBlock(allocator, &rule.variables);

        return rule;
    }

    fn parseBuild(self: *Parser, allocator: std.mem.Allocator) !Build {
        var build = Build.init();
        errdefer build.deinit(allocator);

        var parsing_outputs = true;
        var parsing_rule = true;
        outer: while (try self.lexer.nextToken(allocator)) |token| {
            defer token.deinit(allocator);

            switch (token.token_type) {
                .ident => {
                    if (parsing_outputs) {
                        try build.outputs.append(allocator, try allocator.dupe(u8, token.data));
                    } else {
                        if (parsing_rule) {
                            build.rule = try allocator.dupe(u8, token.data);
                            parsing_rule = false;
                        } else {
                            const input = try std.mem.replaceOwned(u8, allocator, token.data, "$", "");
                            std.mem.replaceScalar(u8, input, '\\', '/');
                            try build.inputs.append(allocator, input);
                        }
                    }
                },
                .colon => {
                    parsing_outputs = false;
                },
                else => {
                    break :outer;
                },
            }
        }

        try self.parseVariableBlock(allocator, &build.variables);

        return build;
    }

    fn parseInclude(self: *Parser, allocator: std.mem.Allocator, io: std.Io) anyerror!void {
        const path_token = try self.lexer.nextToken(allocator) orelse return Error.InvalidInclude;
        defer path_token.deinit(allocator);

        if (self.lexer.getPath()) |path| {
            if (std.fs.path.dirname(path)) |dir| {
                const include_path = try std.fs.path.join(allocator, &.{ dir, path_token.data });
                defer allocator.free(include_path);

                var parser = try Parser.initFile(allocator, io, include_path);

                try parser.begin(allocator, io);
                try self.move(allocator, parser);

                // We do not want to free the allocated elements as they have been moved.
                // Just free the containers.
                parser.variables.deinit(allocator);
                parser.rules.deinit(allocator);
                parser.builds.deinit(allocator);
                parser.lexer.deinit(allocator, io);
            }
        }
    }

    fn parseSubNinja(self: *Parser, allocator: std.mem.Allocator, io: std.Io) !void {
        const path_token = try self.lexer.nextToken(allocator) orelse return Error.InvalidInclude;
        defer path_token.deinit(allocator);

        if (self.lexer.getPath()) |path| {
            if (std.fs.path.dirname(path)) |dir| {
                const subninja_path = try std.fs.path.join(allocator, &.{ dir, path_token.data });
                defer allocator.free(subninja_path);

                var parser = try Parser.initFile(allocator, io, subninja_path);
                parser.parent = self;

                try parser.begin(allocator, io);

                try self.children.append(allocator, parser);
            }
        }
    }

    fn move(self: *Parser, allocator: std.mem.Allocator, other: Parser) !void {
        // Move variables
        {
            var it = other.variables.valueIterator();
            while (it.next()) |variable| {
                if (self.variables.fetchRemove(variable.name)) |removed| {
                    removed.value.deinit(allocator);
                }

                try self.variables.put(allocator, variable.name, variable.*);
            }
        }

        // Move rules
        {
            var it = other.rules.valueIterator();
            while (it.next()) |rule| {
                var to_remove = self.rules.fetchRemove(rule.name);
                if (to_remove) |*remove| {
                    remove.value.deinit(allocator);
                }

                try self.rules.put(allocator, rule.name, rule.*);
            }
        }

        // Move builds
        {
            try self.builds.appendSlice(allocator, other.builds.items);
        }
    }
};

/// Manages parsing a 'ninja' file and emitting a 'build.zig' file.
const Generator = struct {
    /// List of possible errors.
    const Error = error{
        InvalidRule,
    };

    /// Represents a path to an include directory.
    const Include = struct {
        path: []const u8,
        is_dir_after: bool,
    };

    /// Possible include flags.
    const prefix_i_include = "-I";
    const prefix_i_dirafter = "-idirafter";

    fn add(
        self: Generator,
        b: *std.Build,
        path: []const u8,
        options: *Options,
    ) !Result {
        _ = self;
        defer options.deinit(b.allocator);

        const allocator = b.allocator;
        const io = b.graph.io;

        const root_path = try std.fmt.allocPrint(b.allocator, "{f}", .{b.root});
        defer b.allocator.free(root_path);

        const absolute_path = try std.fs.path.resolveAlloc(allocator, &.{
            root_path,
            path,
        });
        defer allocator.free(absolute_path);

        const resolved_path = try resolvePath(allocator, io, absolute_path, options.*);
        defer b.allocator.free(resolved_path);

        Log.minimal("Attempting to parse ninja file '{s}'", .{resolved_path});

        var parser = try Parser.initFile(allocator, io, resolved_path);
        defer parser.deinit(allocator, io);

        try parser.begin(allocator, io);

        var artifacts = try gatherArtifacts(allocator, parser);
        defer artifacts.deinit(allocator);

        const build_dir = std.fs.path.dirname(resolved_path) orelse resolved_path;

        var result = Result{};
        try addParser(b, parser, build_dir, options.*, &result);
        return result;
    }

    fn generate(
        self: Generator,
        allocator: std.mem.Allocator,
        io: std.Io,
        path: []const u8,
        options: *Options,
    ) !void {
        _ = self;
        defer options.deinit(allocator);

        const resolved_path = try resolvePath(allocator, io, path, options.*);
        defer allocator.free(resolved_path);

        Log.minimal("Attempting to parse ninja file '{s}'", .{resolved_path});

        var parser = try Parser.initFile(allocator, io, resolved_path);
        defer parser.deinit(allocator, io);

        try parser.begin(allocator, io);

        Log.minimal("Generating 'build.zig' file", .{});

        const dir = std.fs.path.dirname(resolved_path) orelse {
            std.log.err("Failed to retrieve directory of ninja file '{s}'!", .{resolved_path});
            return;
        };

        const absolute_dir = try std.Io.Dir.cwd().realPathFileAlloc(io, dir, allocator);
        defer allocator.free(absolute_dir);

        const output_path = try std.fs.path.join(allocator, &.{ dir, "build.zig" });
        defer allocator.free(output_path);

        var artifacts = try gatherArtifacts(allocator, parser);
        defer artifacts.deinit(allocator);

        const file = if (std.fs.path.isAbsolute(output_path))
            try std.Io.Dir.createFileAbsolute(io, output_path, .{})
        else
            try std.Io.Dir.cwd().createFile(io, output_path, .{});
        defer file.close(io);

        var buffer: [1024]u8 = undefined;
        var writer = file.writer(io, &buffer);

        try writeHeader(&writer.interface);
        try writeBuildVars(&writer.interface);
        try writeSubParsers(allocator, &writer.interface, parser, absolute_dir);
        try writeArtifacts(allocator, &writer.interface, artifacts, absolute_dir);
        try writeFooter(&writer.interface);

        if (options.print_summary) {
            parser.printSummary();
        }
    }

    fn gatherArtifacts(allocator: std.mem.Allocator, parser: Parser) !Artifact.Collection {
        var artifacts = Artifact.Collection{};

        for (parser.builds.items) |build| {
            var artifact = Artifact{};
            artifact.output_type = .other;

            const command = try getCommand(
                allocator,
                build,
                parser,
            ) orelse try allocator.alloc(u8, 1);
            defer allocator.free(command);

            var tokens = std.mem.tokenizeScalar(u8, command, ' ');
            while (tokens.next()) |token| {
                if (artifact.flags.contains(token)) continue;

                const key = try allocator.dupe(u8, token);
                try artifact.flags.put(allocator, key, {});
            }

            const has_compile_command = std.mem.containsAtLeast(u8, command, 1, " cc ") or
                std.mem.containsAtLeast(u8, command, 1, " c++ ") or
                std.mem.containsAtLeast(u8, command, 1, "clang") or
                std.mem.containsAtLeast(u8, command, 1, "clang++");
            const has_link_command = std.mem.containsAtLeast(u8, command, 1, "zig ar") or
                std.mem.containsAtLeast(u8, command, 1, "bin/ar") or
                std.mem.containsAtLeast(u8, command, 1, "llvm-ar");
            const has_exe_command = if (has_compile_command and std.mem.containsAtLeast(u8, command, 1, "-Wl"))
                true
            else
                false;
            const has_shared_command = std.mem.containsAtLeast(u8, command, 1, "-shared");

            if (has_compile_command) {
                if (has_shared_command) {
                    artifact.output_type = .shared_library;
                } else if (has_exe_command) {
                    artifact.output_type = .executable;
                } else {
                    artifact.output_type = .object;
                }
            } else if (has_link_command) {
                artifact.output_type = .library;
            }

            for (build.inputs.items) |input| {
                switch (artifact.output_type) {
                    .object => {
                        if (isValidSourceFile(input)) {
                            try artifact.inputs.append(allocator, input);
                        }
                    },
                    else => {
                        try artifact.inputs.append(allocator, input);
                    },
                }
            }

            if (artifact.inputs.items.len == 0) {
                artifact.deinit(allocator);
                continue;
            }

            for (build.outputs.items) |output| {
                try artifact.outputs.append(allocator, output);
            }

            var to_remove = std.ArrayListUnmanaged([]const u8).empty;
            defer to_remove.deinit(allocator);

            var it = artifact.flags.iterator();
            while (it.next()) |entry| {
                const flag = entry.key_ptr.*;
                if (!isValidFlag(flag)) {
                    try to_remove.append(allocator, flag);
                }
            }

            for (to_remove.items) |flag| {
                _ = artifact.flags.orderedRemove(flag);
                allocator.free(flag);
            }

            try artifacts.add(allocator, artifact);
        }

        return artifacts;
    }

    fn getFlags(
        allocator: std.mem.Allocator,
        build: Build,
        parser: Parser,
    ) !std.StringHashMapUnmanaged(void) {
        var flags = std.StringHashMapUnmanaged(void).empty;

        const command = getVariable("command", build, parser) orelse return flags;

        try parseFlags(allocator, command.value, &flags);

        var tokens = std.mem.tokenizeAny(u8, command.value, " ");
        while (tokens.next()) |token| {
            if (std.mem.startsWith(u8, token, "$")) {
                const name = token[1..];

                const variable = getVariable(name, build, parser) orelse continue;
                try parseFlags(allocator, variable.value, &flags);
            }
        }

        return flags;
    }

    fn parseFlags(
        allocator: std.mem.Allocator,
        stream: []const u8,
        flags: *std.StringHashMapUnmanaged(void),
    ) !void {
        var tokens = std.mem.tokenizeAny(u8, stream, " ");
        while (tokens.next()) |token| {
            try flags.put(allocator, token, {});
        }
    }

    fn writeSubParsers(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        parser: Parser,
        build_dir: []const u8,
    ) !void {
        for (parser.children.items) |child| {
            try writeSubParsers(allocator, writer, child, build_dir);

            var artifacts = try gatherArtifacts(allocator, child);
            defer artifacts.deinit(allocator);

            try writeArtifacts(allocator, writer, artifacts, build_dir);
        }
    }

    fn writeHeader(writer: *std.Io.Writer) !void {
        try writer.print("const std = @import(\"std\");\n", .{});
        try writer.print("\n", .{});
        try writer.print("pub fn build(b: *std.Build) !void {{\n", .{});
        try writer.flush();
    }

    fn writeFooter(writer: *std.Io.Writer) !void {
        try writer.print("}}\n", .{});
        try writer.flush();
    }

    fn writeBuildVars(writer: *std.Io.Writer) !void {
        try writer.print("    const target = b.standardTargetOptions(.{{}});\n", .{});
        try writer.print("    const optimize = b.standardOptimizeOption(.{{}});\n\n", .{});
        try writer.flush();
    }

    fn writeAddModule(writer: *std.Io.Writer, name: []const u8) !void {
        try writer.print("    const {s} = b.addModule(\"{s}\", .{{\n", .{ name, name });
        try writer.print("        .target = target,\n", .{});
        try writer.print("        .optimize = optimize,\n", .{});
        try writer.print("    }});\n", .{});
        try writer.flush();
    }

    fn writeAddLibrary(writer: *std.Io.Writer, name: []const u8, dynamic: bool) !void {
        const linkage = if (dynamic) ".dynamic" else ".static";
        try writer.print("    const {s} = b.addLibrary(.{{\n", .{name});
        try writer.print("        .name = \"{s}\",\n", .{name});
        try writer.print("        .linkage = {s},\n", .{linkage});
        try writer.print("        .root_module = b.createModule(.{{\n", .{});
        try writer.print("            .target = target,\n", .{});
        try writer.print("            .optimize = optimize,\n", .{});
        try writer.print("        }}),\n", .{});
        try writer.print("    }});\n", .{});
        try writer.flush();
    }

    fn writeAddExecutable(writer: *std.Io.Writer, name: []const u8) !void {
        try writer.print("    const {s} = b.addExecutable(.{{\n", .{name});
        try writer.print("        .name = \"{s}\",\n", .{name});
        try writer.print("        .root_module = b.createModule(.{{\n", .{});
        try writer.print("            .target = target,\n", .{});
        try writer.print("            .optimize = optimize,\n", .{});
        try writer.print("        }}),\n", .{});
        try writer.print("    }});\n", .{});
        try writer.flush();
    }

    fn writeArtifacts(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
    ) !void {
        var libraries_written = std.StringHashMapUnmanaged(void).empty;
        defer libraries_written.deinit(allocator);

        // Write all libraries first
        for (artifacts.list.items) |artifact| {
            try writeArtifactLibrary(
                allocator,
                writer,
                artifact,
                artifacts,
                build_dir,
                &libraries_written,
            );
        }

        // Write all executables next
        for (artifacts.list.items) |artifact| {
            if (artifact.output_type != .executable) continue;

            try writeArtifact(allocator, writer, artifact, artifacts, build_dir);
            try writer.print("\n", .{});
        }
    }

    fn writeArtifactLibrary(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
        written: *std.StringHashMapUnmanaged(void),
    ) !void {
        if (!artifact.isLibrary()) return;
        if (written.contains(artifact.getOutputName())) return;

        // Find any dependencies to write first.
        for (artifact.inputs.items) |input| {
            const ext = std.fs.path.extension(input);
            if (std.mem.eql(u8, ext, ".lib") or std.mem.eql(u8, ext, ".a")) {
                const name = std.fs.path.stem(input);

                for (artifacts.list.items) |dependency| {
                    if (!dependency.isLibrary()) continue;

                    if (std.mem.eql(u8, name, dependency.getOutputName())) {
                        try writeArtifactLibrary(
                            allocator,
                            writer,
                            dependency,
                            artifacts,
                            build_dir,
                            written,
                        );
                        break;
                    }
                }
            }
        }

        try writeArtifact(allocator, writer, artifact, artifacts, build_dir);
        try writer.print("\n", .{});

        try written.put(allocator, artifact.getOutputName(), {});
    }

    fn writeArtifact(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
    ) !void {
        const name = try artifact.getValidOutputName(allocator);
        defer allocator.free(name);

        switch (artifact.output_type) {
            .executable => {
                try writeAddExecutable(writer, name);
            },
            .library, .shared_library => {
                try writeAddLibrary(writer, name, artifact.output_type == .shared_library);
            },
            else => return,
        }

        var input_artifacts = try getInputArtifacts(allocator, artifact, artifacts);
        defer input_artifacts.deinit(allocator);

        var written = std.ArrayListUnmanaged(Artifact).empty;
        defer written.deinit(allocator);

        var includes = std.ArrayListUnmanaged(Include).empty;
        defer includes.deinit(allocator);

        var found_cpp = false;
        outer: for (input_artifacts.items) |input_artifact| {
            try appendIncludePaths(allocator, &includes, input_artifact);

            for (written.items) |item| {
                if (item.hasSameOutputs(input_artifact)) continue :outer;
            }

            try writer.print("    {s}.root_module.addCSourceFiles(.{{\n", .{name});
            try writer.print("        .files = &.{{\n", .{});
            try writer.flush();

            try writeInputs(allocator, writer, input_artifact, build_dir);
            try written.append(allocator, input_artifact);

            if (!found_cpp) {
                found_cpp = hasCPPFile(input_artifact);
            }

            for (input_artifacts.items) |inner| {
                if (input_artifact.hasSameOutputs(inner)) continue;

                if (input_artifact.hasSameFlags(inner)) {
                    try writeInputs(allocator, writer, inner, build_dir);
                    try written.append(allocator, inner);

                    if (!found_cpp) {
                        found_cpp = hasCPPFile(inner);
                    }
                }
            }

            try writer.print("        }},\n", .{});
            try writer.print("        .flags = &.{{\n", .{});

            var it = input_artifact.flags.iterator();
            while (it.next()) |entry| {
                const flag = entry.key_ptr;

                if (isIncludeFlag(flag.*)) {
                    continue;
                }

                try writer.print("            \"{s}\",\n", .{flag.*});
                try writer.flush();
            }

            try writer.print("        }},\n", .{});
            try writer.print("    }});\n", .{});
            try writer.flush();

            if (found_cpp) {
                try writer.print("    {s}.root_module.link_libcpp = true;\n", .{name});
            } else {
                try writer.print("    {s}.root_module.link_libc = true;\n", .{name});
            }

            try writeLinkLibraries(allocator, writer, artifact);
        }

        for (includes.items) |include| {
            const relative = try std.fs.path.relative(allocator, ".", null, build_dir, include.path);
            defer allocator.free(relative);

            std.mem.replaceScalar(u8, relative, '\\', '/');

            try writer.print("    {s}.root_module.{s}(b.path(\"{s}\"));\n", .{
                name,
                if (include.is_dir_after) "addAfterIncludePath" else "addIncludePath",
                relative,
            });
        }

        if (artifact.output_type == .executable) {
            try writer.print("    b.installArtifact({s});\n", .{name});
            try writer.flush();
        }

        try writeLinkSystemLibraries(allocator, writer, artifact);
    }

    fn hasCPPFile(artifact: Artifact) bool {
        for (artifact.inputs.items) |file| {
            const sanitized = sanitizeSourceFile(file) orelse file;
            const ext = std.fs.path.extension(sanitized);
            if (std.mem.eql(u8, ext, ".cpp") or std.mem.eql(u8, ext, ".cc")) {
                return true;
            }
        }

        return false;
    }

    fn writeInputs(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
        build_dir: []const u8,
    ) !void {
        for (artifact.inputs.items) |file| {
            const real_path = sanitizeSourceFile(file) orelse file;
            const relative = try std.fs.path.relativeAlloc(allocator, build_dir, null, ".", real_path);
            defer allocator.free(relative);

            std.mem.replaceScalar(u8, relative, '\\', '/');

            try writer.print("            \"{s}\",\n", .{relative});
            try writer.flush();
        }
    }

    fn writeImports(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
    ) !void {
        switch (artifact.output_type) {
            .executable, .library => {},
            else => return,
        }

        var added = std.StringHashMapUnmanaged(void).empty;
        defer added.deinit(allocator);

        const output_name = try artifact.getValidOutputName(allocator);
        defer allocator.free(output_name);

        for (artifact.inputs.items) |input| {
            const ext = std.fs.path.extension(input);
            if (std.mem.eql(u8, ext, ".lib") or std.mem.eql(u8, ext, ".a")) {
                const name = std.fs.path.stem(input);
                const sanitized_name = try sanitizeName(allocator, name);
                defer allocator.free(sanitized_name);

                if (added.contains(name)) continue;
                try added.put(allocator, name, {});

                try writer.print("    {s}{s}.addImport(\"{s}\", {s});\n", .{
                    output_name,
                    if (artifact.output_type == .executable) ".root_module" else "",
                    name,
                    sanitized_name,
                });
            }
        }
    }

    fn writeLinkLibraries(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
    ) !void {
        switch (artifact.output_type) {
            .executable, .library, .shared_library => {},
            else => return,
        }

        var libraries = try gatherLibraries(allocator, artifact);
        defer libraries.deinit(allocator);

        var added = std.StringHashMapUnmanaged(void).empty;
        defer added.deinit(allocator);

        const output_name = try artifact.getValidOutputName(allocator);
        defer allocator.free(output_name);

        var it = libraries.iterator();
        while (it.next()) |entry| {
            const sanitized_name = try sanitizeName(allocator, entry.key_ptr.*);
            defer allocator.free(sanitized_name);

            try writer.print("    {s}.root_module.linkLibrary({s});\n", .{
                output_name,
                sanitized_name,
            });
        }
    }

    fn writeLinkSystemLibraries(
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer,
        artifact: Artifact,
    ) !void {
        switch (artifact.output_type) {
            .executable, .library, .shared_library => {},
            else => return,
        }

        const output_name = try artifact.getValidOutputName(allocator);
        defer allocator.free(output_name);

        var libs = try getSystemLibraries(allocator, artifact);
        defer libs.deinit(allocator);

        for (libs.items) |lib| {
            try writer.print("    {s}.root_module.linkSystemLibrary(\"{s}\", .{{}});\n", .{
                output_name,
                lib,
            });
        }
    }

    fn isValidSourceFile(file: []const u8) bool {
        // Find the '|' operator, used for denoting implicit dependencies.
        const real_path = if (sanitizeSourceFile(file)) |real| real else file;

        const stem = std.fs.path.stem(real_path);
        if (std.mem.eql(u8, stem, "CMakeCCompilerABI") or
            std.mem.eql(u8, stem, "CMakeCXXCompilerABI"))
        {
            return false;
        }

        const extensions: []const []const u8 = &.{
            ".c",
            ".cc",
            ".cpp",
        };

        const ext = std.fs.path.extension(real_path);
        for (extensions) |item| {
            if (std.mem.eql(u8, item, ext)) {
                return true;
            }
        }

        return false;
    }

    fn sanitizeSourceFile(file: []const u8) ?[]const u8 {
        return if (std.mem.find(u8, file, "|")) |index|
            file[0..index]
        else
            file;
    }

    fn isValidFlag(flag: []const u8) bool {
        if (!(std.mem.startsWith(u8, flag, "-") or std.mem.startsWith(u8, flag, "/"))) {
            return false;
        }

        // Ignore 'compile' and 'output' flag
        if (std.mem.eql(u8, flag, "-c")) return false;
        if (std.mem.eql(u8, flag, "/c")) return false;
        if (std.mem.eql(u8, flag, "-o")) return false;
        if (std.mem.eql(u8, flag, "-D_MT")) return false;
        if (std.mem.eql(u8, flag, "-O3")) return false;
        if (std.mem.eql(u8, flag, "-MT")) return false;
        if (std.mem.eql(u8, flag, "-Xclang")) return false;
        if (std.mem.eql(u8, flag, "-D_DLL")) return false;
        if (std.mem.eql(u8, flag, "-DNDEBUG")) return false;
        if (std.mem.eql(u8, flag, "-MD")) return false;
        if (std.mem.eql(u8, flag, "-MMD")) return false;
        if (std.mem.eql(u8, flag, "-MF")) return false;
        if (std.mem.eql(u8, flag, "-Wundef")) return false;
        if (std.mem.eql(u8, flag, "-D_MBCS")) return false;
        if (std.mem.eql(u8, flag, "-include")) return false;
        if (std.mem.eql(u8, flag, "-include-pch")) return false;

        if (std.mem.startsWith(u8, flag, "--dependent-lib")) return false;

        return true;
    }

    fn getVariable(name: []const u8, build: Build, parser: Parser) ?Variable {
        if (build.variables.get(name)) |variable| {
            return variable;
        }

        const rule_name = build.rule orelse return null;
        const rule = getRule(rule_name, parser) orelse return null;
        if (rule.variables.get(name)) |variable| {
            return variable;
        }

        if (parser.variables.get(name)) |variable| {
            return variable;
        }

        if (parser.parent) |parent| {
            if (getVariable(name, build, parent.*)) |variable| {
                return variable;
            }
        }

        return null;
    }

    fn getRule(name: []const u8, parser: Parser) ?Rule {
        if (parser.rules.get(name)) |rule| {
            return rule;
        }

        if (parser.parent) |parent| {
            if (getRule(name, parent.*)) |rule| {
                return rule;
            }
        }

        return null;
    }

    /// Retrieves the contents of a variable and resolve all of its
    /// variable referecnes.
    fn resolveVariable(
        allocator: std.mem.Allocator,
        name: []const u8,
        build: Build,
        parser: Parser,
    ) !?[]const u8 {
        var result = std.ArrayListUnmanaged(u8).empty;

        const variable = getVariable(name, build, parser) orelse return null;

        var it = std.mem.tokenizeScalar(u8, variable.value, ' ');
        while (it.next()) |token| {
            const resolved_token = blk: {
                if (std.mem.startsWith(u8, token, "\"")) {
                    try result.append(allocator, '"');
                    break :blk token[1..];
                }

                break :blk token;
            };

            if (std.mem.startsWith(u8, resolved_token, "$")) {
                if (try resolveVariable(
                    allocator,
                    resolved_token[1..],
                    build,
                    parser,
                )) |sub_variable| {
                    defer allocator.free(sub_variable);

                    try result.appendSlice(allocator, sub_variable);
                } else {
                    try result.appendSlice(allocator, resolved_token);
                }
            } else {
                try result.appendSlice(allocator, resolved_token);
            }

            try result.append(allocator, ' ');
        }

        if (result.items.len > 0) {
            _ = result.orderedRemove(result.items.len - 1);
        }

        return try result.toOwnedSlice(allocator);
    }

    fn getCommand(
        allocator: std.mem.Allocator,
        build: Build,
        parser: Parser,
    ) !?[]const u8 {
        const command = try resolveVariable(
            allocator,
            "command",
             build,
             parser,
        ) orelse return null;
        defer allocator.free(command);

        var result = std.ArrayListUnmanaged(u8).fromOwnedSlice(try allocator.dupe(u8, command));
        try combineTokens(allocator, &result, prefix_i_include);
        try combineTokens(allocator, &result, prefix_i_dirafter);

        return try result.toOwnedSlice(allocator);
    }

    fn combineTokens(
        allocator: std.mem.Allocator,
        string: *std.ArrayListUnmanaged(u8),
        flag: []const u8,
    ) !void {
        var start: usize = 0;
        while (std.mem.findPos(u8, string.items, start, flag)) |index| {
            const flag_end = index + flag.len;

            if (std.mem.findNonePos(u8, string.items, flag_end, " ")) |token_start| {
                try string.replaceRange(allocator, flag_end, token_start - flag_end, "");
                start = token_start;
            } else {
                start = index + flag.len;
            }
        }
    }

    fn resolvePath(
        allocator: std.mem.Allocator,
        io: std.Io,
        path: []const u8,
        options: Options,
    ) ![]const u8 {
        // Check if given path is a 'build.ninja' file or a directory.
        const extension = std.fs.path.extension(path);
        if (std.mem.eql(u8, extension, ".ninja")) {
            return allocator.dupe(u8, path);
        } else {
            const open_options = std.Io.Dir.OpenOptions{ .iterate = true };
            const dir = if (std.fs.path.isAbsolute(path))
                try std.Io.Dir.openDirAbsolute(io, path, open_options)
            else
                try std.Io.Dir.cwd().openDir(io, path, open_options);

            defer dir.close(io);

            var it = dir.iterate();
            while (try it.next(io)) |entry| {
                if (entry.kind != .file) continue;

                if (std.mem.eql(u8, entry.name, "build.ninja")) {
                    Log.minimal("Found 'build.ninja' file in given path.", .{});
                    return std.fs.path.join(allocator, &.{ path, entry.name });
                } else if (std.mem.eql(u8, entry.name, "CMakeLists.txt")) {
                    const cmake_options = cmake.CMakeOptions{
                        .build_type = .fromOptimizeMode(options.configuration),
                        .bin_path = options.cmake_bin_path,
                        .definitions = options.definitions,
                        .verbose = options.verbosity == .verbose,
                    };
                    const result = try cmake.generate(
                        allocator,
                        io,
                        path,
                        cmake_options,
                    );

                    return result.ninja_path orelse std.Io.File.OpenError.FileNotFound;
                }
            }
        }

        return std.Io.File.OpenError.FileNotFound;
    }

    fn getInputArtifacts(
        allocator: std.mem.Allocator,
        artifact: Artifact,
        artifacts: Artifact.Collection,
    ) !std.ArrayListUnmanaged(Artifact) {
        var result = std.ArrayListUnmanaged(Artifact).empty;

        outer: for (artifact.inputs.items) |input| {
            const input_artifact = artifacts.getByOutput(input) orelse continue;
            if (input_artifact.inputs.items.len == 0) continue;

            for (input_artifact.inputs.items) |file| {
                if (!isValidSourceFile(file)) continue :outer;
            }

            try result.append(allocator, input_artifact);
        }

        return result;
    }

    fn getSystemLibraries(
        allocator: std.mem.Allocator,
        artifact: Artifact,
    ) !std.ArrayListUnmanaged([]const u8) {
        var result = std.ArrayListUnmanaged([]const u8).empty;
        errdefer result.deinit(allocator);

        var existing = std.StringHashMapUnmanaged(void).empty;
        defer existing.deinit(allocator);

        var flags = artifact.flags.iterator();
        while (flags.next()) |entry| {
            const flag = entry.key_ptr;

            if (!std.mem.startsWith(u8, flag.*, "-l")) {
                continue;
            }

            const name = flag.*[2..];
            const stem = std.fs.path.stem(name);

            if (existing.contains(stem)) continue;

            if (isValidSystemLibrary(stem)) {
                try result.append(allocator, stem);
                try existing.put(allocator, stem, {});
            }
        }

        return result;
    }

    fn isValidSystemLibrary(name: []const u8) bool {
        // This seems to be an old win32 system library. Ignore this library for now.
        if (std.mem.eql(u8, name, "oldnames")) {
            return false;
        }

        return true;
    }

    fn addModule(
        b: *std.Build,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
        options: Options,
    ) !void {
        if (artifact.output_type != .library) return;

        const module = b.addModule(artifact.getOutputName(), .{
            .target = options.target,
            .optimize = options.configuration,
        });

        try addSourceFiles(module, artifact, artifacts, build_dir);
    }

    fn addParser(
        b: *std.Build,
        parser: Parser,
        build_dir: []const u8,
        options: Options,
        result: *Result,
    ) !void {
        const allocator = b.allocator;

        // Add all sub-parsers first.
        for (parser.children.items) |child| {
            try addParser(b, child, build_dir, options, result);
        }

        var artifacts = try gatherArtifacts(allocator, parser);
        defer artifacts.deinit(allocator);

        // Add all libraries first
        for (artifacts.list.items) |artifact| {
            if (artifact.output_type != .library) continue;

            if (try addLibrary(b, artifact, artifacts, build_dir, options)) |step| {
                try result.libraries.put(
                    allocator,
                    try allocator.dupe(u8, artifact.getOutputName()),
                    step,
                );

                try addLinkLibraries(step, artifact, result.*);
            }
        }

        // Add all executables next
        for (artifacts.list.items) |artifact| {
            if (artifact.output_type != .executable) continue;

            if (try addExecutable(b, artifact, artifacts, build_dir, options)) |step| {
                try result.exes.put(
                    allocator,
                    try allocator.dupe(u8, artifact.getOutputName()),
                    step,
                );

                try addLinkLibraries(step, artifact, result.*);
            }
        }
    }

    fn addLibrary(
        b: *std.Build,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
        options: Options,
    ) !?*std.Build.Step.Compile {
        if (artifact.output_type != .library) return null;

        const library = b.addLibrary(.{
            .name = artifact.getOutputName(),
            .linkage = if (artifact.output_type == .shared_library) .dynamic else .static,
            .root_module = b.createModule(.{
                .target = options.target,
                .optimize = options.configuration,
            }),
        });

        try addSourceFiles(library.root_module, artifact, artifacts, build_dir);

        return library;
    }

    fn addExecutable(
        b: *std.Build,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
        options: Options,
    ) !?*std.Build.Step.Compile {
        if (artifact.output_type != .executable) return null;

        const exe = b.addExecutable(.{
            .name = artifact.getOutputName(),
            .root_module = b.createModule(.{
                .target = options.target,
                .optimize = options.configuration,
            }),
        });

        try addSourceFiles(exe.root_module, artifact, artifacts, build_dir);

        return exe;
    }

    fn addSourceFiles(
        module: *std.Build.Module,
        artifact: Artifact,
        artifacts: Artifact.Collection,
        build_dir: []const u8,
    ) !void {
        const allocator = module.owner.allocator;

        var input_artifacts = try getInputArtifacts(allocator, artifact, artifacts);
        defer input_artifacts.deinit(allocator);

        var includes = std.ArrayListUnmanaged(Include).empty;
        defer includes.deinit(allocator);

        var written = std.ArrayListUnmanaged(Artifact).empty;
        defer written.deinit(allocator);

        var files = std.ArrayListUnmanaged([]const u8).empty;
        var flags = std.ArrayListUnmanaged([]const u8).empty;

        const root_dir = try std.fmt.allocPrint(allocator, "{f}", .{module.owner.root});
        defer allocator.free(root_dir);

        outer: for (input_artifacts.items) |input_artifact| {
            try appendIncludePaths(allocator, &includes, input_artifact);

            for (written.items) |item| {
                if (item.hasSameOutputs(input_artifact)) continue :outer;
            }

            try written.append(allocator, input_artifact);
            try gatherSourceFiles(allocator, &files, input_artifact, build_dir, root_dir);

            for (input_artifacts.items) |inner| {
                if (input_artifact.hasSameOutputs(inner)) continue;

                if (input_artifact.hasSameFlags(inner)) {
                    try written.append(allocator, inner);
                    try gatherSourceFiles(allocator, &files, inner, build_dir, root_dir);
                }
            }

            var it = input_artifact.flags.iterator();
            while (it.next()) |entry| {
                const flag = entry.key_ptr;

                if (std.mem.startsWith(u8, flag.*, prefix_i_include) or
                    std.mem.startsWith(u8, flag.*, prefix_i_dirafter)) {
                    continue;
                }

                try flags.append(allocator, flag.*);
            }
        }

        var found_cpp = false;
        for (files.items) |file| {
            const ext = std.fs.path.extension(file);
            if (std.mem.eql(u8, ext, ".cpp") or std.mem.eql(u8, ext, ".cc")) {
                found_cpp = true;
                break;
            }
        }

        if (found_cpp) {
            module.link_libcpp = true;
        } else {
            module.link_libc = true;
        }

        module.addCSourceFiles(.{
            .files = try files.toOwnedSlice(allocator),
            .flags = try flags.toOwnedSlice(allocator),
        });

        for (includes.items) |include| {
            const include_resolved = blk: {
                if (!std.fs.path.isAbsolute(include.path)) {
                    break :blk try resolveLocalPath(allocator, build_dir, include.path);
                } else {
                    break :blk try allocator.dupe(u8, include.path);
                }
            };
            defer allocator.free(include_resolved);

            const relative = try std.fs.path.relative(allocator, build_dir, null, root_dir, include_resolved);
            if (include.is_dir_after) {
                module.addAfterIncludePath(module.owner.path(relative));
            } else {
                module.addIncludePath(module.owner.path(relative));
            }
        }
    }

    fn addLinkLibraries(
        compile: *std.Build.Step.Compile,
        artifact: Artifact,
        result: Result,
    ) !void {
        const allocator = compile.root_module.owner.allocator;

        var libraries = try gatherLibraries(allocator, artifact);
        defer libraries.deinit(allocator);

        var it = libraries.iterator();
        while (it.next()) |entry| {
            compile.root_module.linkLibrary(result.libraries.get(entry.key_ptr.*).?);
        }
    }

    fn gatherSourceFiles(
        allocator: std.mem.Allocator,
        files: *std.ArrayListUnmanaged([]const u8),
        artifact: Artifact,
        build_dir: []const u8,
        root_dir: []const u8,
    ) !void {
        for (artifact.inputs.items) |file| {
            const real_path = sanitizeSourceFile(file) orelse file;
            const relative = try std.fs.path.relativeAlloc(allocator, build_dir, null, root_dir, real_path);
            try files.append(allocator, relative);
        }
    }

    fn gatherLibraries(
        allocator: std.mem.Allocator,
        artifact: Artifact,
    ) !std.StringArrayHashMapUnmanaged(void) {
        var result = std.StringArrayHashMapUnmanaged(void).empty;
        errdefer result.deinit(allocator);

        const output_name = try artifact.getValidOutputName(allocator);
        defer allocator.free(output_name);

        for (artifact.inputs.items) |input| {
            const ext = std.fs.path.extension(input);
            if (std.mem.eql(u8, ext, ".lib") or std.mem.eql(u8, ext, ".a")) {
                var name = std.fs.path.stem(input);
                if (std.mem.startsWith(u8, name, "lib")) {
                    name = name[3..];
                }

                if (result.contains(name)) continue;
                try result.put(allocator, name, {});
            }
        }

        return result;
    }

    fn isIncludeFlag(flag: []const u8) bool {
        return std.mem.startsWith(u8, flag, "-I") or
            std.mem.startsWith(u8, flag, "-idirafter");
    }

    fn appendIncludePaths(
        allocator: std.mem.Allocator,
        includes: *std.ArrayListUnmanaged(Include),
        artifact: Artifact,
    ) !void {
        var flags = artifact.flags.iterator();
        while (flags.next()) |entry| {
            const flag = entry.key_ptr;

            const prefix_maybe: ?[]const u8 = if (std.mem.startsWith(u8, flag.*, "-I"))
                "-I"
            else if (std.mem.startsWith(u8, flag.*, "-idirafter"))
                "-idirafter"
            else
                null;

            const prefix = prefix_maybe orelse continue;
            const start = prefix.len;
            const path = blk: {
                if (flag.*[start] == '"') {
                    if (std.mem.find(u8, flag.*[(start+1)..], "\"")) |index| {
                        break :blk flag.*[(start+1)..(start+index+1)];
                    } else {
                        break :blk flag.*[(start+1)..];
                    }
                } else {
                    break :blk flag.*[start..];
                }
            };

            const is_dir_after = std.mem.eql(u8, prefix, "-idirafter");

            var found = false;
            for (includes.items) |include| {
                if (std.mem.eql(u8, path, include.path)) {
                    found = true;
                    break;
                }
            }

            if (!found) {
                try includes.append(allocator, .{
                    .path = path,
                    .is_dir_after = is_dir_after,
                });
            }
        }
    }
};

const cmake = struct {
    /// The build directory where cmake artifacts will be written.
    const build_path = "Build";

    /// Represents the configuration to be passed in via '-DCMAKE_BUILD_TYPE'.
    const BuildType = enum {
        debug,
        release,
        rel_with_deb_info,
        min_size_rel,
        custom,

        fn fromOptimizeMode(mode: std.builtin.OptimizeMode) BuildType {
            return switch (mode) {
                .Debug => .debug,
                else => .release,
            };
        }

        fn toStr(self: BuildType) []const u8 {
            return switch (self) {
                .debug => "Debug",
                .release => "Release",
                .rel_with_deb_info => "RelWithDebInfo",
                .min_size_rel => "MinSizeRel",
                .custom => "",
            };
        }
    };

    /// List of options for controlling 'cmake' to generate a 'build.ninja' file.
    const CMakeOptions = struct {
        /// The build type to use
        build_type: BuildType = .release,

        /// Path containing the cmake executable
        bin_path: ?[]const u8 = null,

        /// Should more information about the 'cmake' command execution be printed?
        verbose: bool = false,

        /// List of definitions to add when invoking CMake.
        definitions: std.StringHashMapUnmanaged([]const u8) = .empty,
    };

    /// Result from generating a 'build.ninja' using 'cmake'.
    const GenerateResult = struct {
        const fail = GenerateResult{};

        /// Did it succeed?
        success: bool = false,

        /// The caller owns this memory. Uses same allocator given to function.
        /// The path to the generated 'build.ninja' file.
        ninja_path: ?[]const u8 = null,

        fn deinit(self: GenerateResult, allocator: std.mem.Allocator) void {
            allocator.free(self.ninja_path);
        }
    };

    /// List of arguments to be passed to the 'cmake' command. Keeps track of arguments
    /// that needed a memory allocation will be properly freed on 'deinit'.
    const Arguments = struct {
        allocator: std.mem.Allocator,
        list: std.ArrayListUnmanaged([]const u8) = .empty,
        free: std.ArrayListUnmanaged(usize) = .empty,

        fn init(allocator: std.mem.Allocator) Arguments {
            return .{ .allocator = allocator };
        }

        fn deinit(self: *Arguments) void {
            for (self.free.items) |index| {
                self.allocator.free(self.list.items[index]);
            }

            self.list.deinit(self.allocator);
            self.free.deinit(self.allocator);
        }

        fn append(self: *Arguments, arg: []const u8) !void {
            try self.list.append(self.allocator, arg);
        }

        fn appendFormat(self: *Arguments, comptime fmt: []const u8, args: anytype) !void {
            const buffer = try std.fmt.allocPrint(self.allocator, fmt, args);
            try self.list.append(self.allocator, buffer);
            try self.free.append(self.allocator, self.list.items.len - 1);
        }
    };

    fn generate(
        allocator: std.mem.Allocator,
        io: std.Io,
        path: []const u8,
        options: CMakeOptions,
    ) !GenerateResult {
        Log.minimal("Running 'cmake' to generate 'build.ninja' file.", .{});

        var arguments = Arguments.init(allocator);
        defer arguments.deinit();

        const bin_path = options.bin_path orelse "";
        try arguments.appendFormat("{s}{s}", .{ bin_path, exeName() });
        try arguments.append("-G Ninja");
        try arguments.append("-B");
        try arguments.appendFormat("{s}/{s}", .{ path, build_path });
        try arguments.append("-S");
        try arguments.append(path);
        try arguments.append("-DCMAKE_AR='zig ar'");
        try arguments.append("-DCMAKE_C_COMPILER=zig;cc");
        try arguments.append("-DCMAKE_C_COMPILER_AR='zig ar'");
        try arguments.append("-DCMAKE_C_COMPILER_LINKER='zig ld.lld'");
        try arguments.append("-DCMAKE_C_COMPILER_RANLIB='zig ranlib'");
        try arguments.append("-DCMAKE_CXX_COMPILER=zig;c++");
        try arguments.append("-DCMAKE_CXX_COMPILER_AR='zig ar'");
        try arguments.append("-DCMAKE_CXX_COMPILER_LINKER='zig ld.lld'");
        try arguments.append("-DCMAKE_CXX_COMPILER_RANLIB='zig ranlib'");
        try arguments.append("-DCMAKE_MAKE_PROGRAM=ninja");
        try arguments.appendFormat("-DCMAKE_BUILD_TYPE={s}", .{options.build_type.toStr()});

        var definitions = options.definitions.iterator();
        while (definitions.next()) |definition| {
            if (definition.value_ptr.len == 0) {
                try arguments.appendFormat("-D{s}", .{definition.key_ptr.*});
            } else {
                try arguments.appendFormat("-D{s}={s}", .{
                    definition.key_ptr.*,
                    definition.value_ptr.*,
                });
            }
        }

        var command = std.ArrayListUnmanaged(u8).empty;
        defer command.deinit(allocator);

        for (arguments.list.items) |arg| {
            try command.appendSlice(allocator, arg);
            try command.append(allocator, ' ');
        }

        Log.minimal("Running command '{s}'", .{command.items});

        const result = std.process.run(allocator, io, .{
            .argv = arguments.list.items,
        }) catch |err| {
            switch (err) {
                std.process.RunError.FileNotFound => {
                    std.log.err("'cmake' executable was not found!", .{});
                    return .fail;
                },
                else => return err,
            }
        };
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);

        const dir_or_error = if (std.fs.path.isAbsolute(path))
            std.Io.Dir.openDirAbsolute(io, path, .{})
        else
            std.Io.Dir.cwd().openDir(io, path, .{});

        const dir = dir_or_error catch {
            printResult(result);
            return .fail;
        };
        defer dir.close(io);

        dir.access(io, build_path ++ "/build.ninja", .{}) catch |err| {
            std.log.err("Failed to generate 'build.ninja' file: {}", .{err});
            printResult(result);
            return .fail;
        };

        if (result.term != .exited or options.verbose) {
            printResult(result);
        }

        return .{
            .success = true,
            .ninja_path = try std.fmt.allocPrint(allocator, "{s}/{s}/build.ninja", .{ path, build_path }),
        };
    }

    fn exeName() []const u8 {
        return switch (builtin.os.tag) {
            .windows => "cmake.exe",
            else => "cmake",
        };
    }

    fn printResult(result: std.process.RunResult) void {
        std.log.warn("stdout\n{s}", .{result.stdout});
        std.log.err("stderr\n{s}", .{result.stderr});
    }
};

/// Central location for all logging behavior.
const Log = struct {
    /// This will be set by the user through the 'Options' struct.
    var verbosity: Verbosity = .minimal;

    fn minimal(comptime format: []const u8, args: anytype) void {
        switch (verbosity) {
            .none => return,
            else => {},
        }

        std.log.info(format, args);
    }

    fn verbose(comptime format: []const u8, args: anytype) void {
        switch (verbosity) {
            .none, .minimal => return,
            else => {},
        }

        std.log.info(format, args);
    }
};

fn sanitizeName(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    return try std.mem.replaceOwned(u8, allocator, name, "-", "_");
}

fn resolveLocalPath(
    allocator: std.mem.Allocator,
    absolute: []const u8,
    relative: []const u8,
) ![]const u8 {
    const sep_token = std.fmt.comptimePrint("{c}", .{std.fs.path.sep});
    const parent_dir_token = std.fmt.comptimePrint("..{s}", .{sep_token});

    const absolute_alloc = try allocator.dupe(u8, absolute);
    const relative_alloc = try allocator.dupe(u8, relative);

    defer allocator.free(absolute_alloc);
    defer allocator.free(relative_alloc);

    std.mem.replaceScalar(u8, absolute_alloc, '/', std.fs.path.sep);
    std.mem.replaceScalar(u8, relative_alloc, '/', std.fs.path.sep);

    var absolute_slice = trim(absolute_alloc, "\"");
    var relative_slice = trim(relative_alloc, "\"");

    var count: i32 = 0;
    while (std.mem.find(u8, relative_slice, parent_dir_token)) |index| {
        count += 1;
        relative_slice = relative_slice[(index + parent_dir_token.len)..];
    }

    var parent_count: i32 = 0;
    while (std.mem.findLast(u8, absolute_slice, sep_token)) |index| {
        absolute_slice = absolute_slice[0..index];
        parent_count += 1;
        if (parent_count >= count) break;
    }

    return try std.fmt.allocPrint(allocator, "{s}{s}{s}", .{
        absolute_slice,
        sep_token,
        relative_slice,
    });
}

fn trim(string: []const u8, token: []const u8) []const u8 {
    var result = string;

    if (std.mem.startsWith(u8, result, token)) {
        result = result[token.len..];
    }

    if (std.mem.endsWith(u8, result, token)) {
        result = result[0..(result.len - token.len)];
    }

    return result;
}

//
// Tests
//

test "lexer" {
    const stream =
        \\cflags = -Wall
        \\# not_a_var = true
        \\
        \\include Dir/rules.ninja
        \\
        \\subninja Dir/clib.ninja
        \\
        \\rule cc
        \\    command = gcc $cflags -c $in -o $out
        \\
        \\build foo.o: cc foo.c
        \\
        \\build bar.o: cc C$:\Some$ Folder\bar.c
    ;

    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var lexer = Lexer.initStream(stream);
    defer lexer.deinit(allocator, io);

    try expectEqualToken(allocator, .init(.ident, "cflags"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.equals, "="), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "-Wall"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.comment, "# not_a_var = true"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.include, "include"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "Dir/rules.ninja"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.subninja, "subninja"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "Dir/clib.ninja"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.rule, "rule"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "cc"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.indent, ""), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "command"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.equals, "="), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "gcc"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "$cflags"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "-c"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "$in"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "-o"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "$out"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.build, "build"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "foo.o"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.colon, ":"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "cc"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "foo.c"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.new_line, "\n"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.build, "build"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "bar.o"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.colon, ":"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "cc"), try lexer.nextToken(allocator));
    try expectEqualToken(allocator, .init(.ident, "C$:\\Some$ Folder\\bar.c"), try lexer.nextToken(allocator));
}

test "parser" {
    const stream =
        \\cflags = -Wall
        \\
        \\rule cc
        \\    command = gcc $cflags -c $in -o $out
        \\    rulevar = 0
        \\
        \\build foo.o: cc foo.c
        \\    buildvar1 = true
        \\    buildvar2 = 5
        \\
        \\build bar.o: cc C$:\Some$ Folder\bar.c
    ;

    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var parser = Parser.initStream(stream);
    defer parser.deinit(allocator, io);

    try parser.begin(allocator, io);

    try std.testing.expectEqual(1, parser.variables.count());
    try std.testing.expectEqualStrings("cflags", parser.variables.get("cflags").?.name);
    try std.testing.expectEqualStrings("-Wall", parser.variables.get("cflags").?.value);

    const rule = parser.rules.get("cc") orelse unreachable;
    try std.testing.expectEqual(1, parser.rules.count());
    try std.testing.expectEqual(2, rule.variables.count());
    try std.testing.expectEqualStrings("cc", rule.name);
    try std.testing.expectEqualStrings("command", rule.variables.get("command").?.name);
    try std.testing.expectEqualStrings("gcc $cflags -c $in -o $out", rule.variables.get("command").?.value);
    try std.testing.expectEqualStrings("rulevar", rule.variables.get("rulevar").?.name);
    try std.testing.expectEqualStrings("0", rule.variables.get("rulevar").?.value);

    const build1 = parser.builds.items[0];
    try std.testing.expectEqual(2, parser.builds.items.len);
    try std.testing.expectEqual(1, build1.outputs.items.len);
    try std.testing.expectEqual(1, build1.inputs.items.len);
    try std.testing.expectEqual(2, build1.variables.count());
    try std.testing.expectEqualStrings("cc", build1.rule.?);
    try std.testing.expectEqualStrings("foo.o", build1.outputs.items[0]);
    try std.testing.expectEqualStrings("foo.c", build1.inputs.items[0]);
    try std.testing.expectEqualStrings("buildvar1", build1.variables.get("buildvar1").?.name);
    try std.testing.expectEqualStrings("true", build1.variables.get("buildvar1").?.value);
    try std.testing.expectEqualStrings("buildvar2", build1.variables.get("buildvar2").?.name);
    try std.testing.expectEqualStrings("5", build1.variables.get("buildvar2").?.value);

    const build2 = parser.builds.items[1];
    try std.testing.expectEqual(1, build2.outputs.items.len);
    try std.testing.expectEqual(1, build2.inputs.items.len);
    try std.testing.expectEqual(0, build2.variables.count());
    try std.testing.expectEqualStrings("bar.o", build2.outputs.items[0]);
    try std.testing.expectEqualStrings("C:/Some Folder/bar.c", build2.inputs.items[0]);

    const command = try Generator.resolveVariable(allocator, "command", build1, parser) orelse unreachable;
    defer allocator.free(command);

    try std.testing.expectEqualStrings("gcc -Wall -c $in -o $out", command);
}

fn expectEqualTokenType(expected: Lexer.Token.Type, actual: Lexer.Token.Type) !void {
    try std.testing.expectEqual(expected, actual);
}

fn expectEqualToken(allocator: std.mem.Allocator, expected: Lexer.Token, actual: ?Lexer.Token) !void {
    const actual_ = actual orelse unreachable;
    defer actual_.deinit(allocator);

    try expectEqualTokenType(expected.token_type, actual_.token_type);
    try std.testing.expectEqualStrings(expected.data, actual_.data);
}
