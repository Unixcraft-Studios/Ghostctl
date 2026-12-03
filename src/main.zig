const std = @import("std");
const posix = std.posix;
const ghostctl = @import("ghostctl");
const GhostctlEngine = ghostctl.GhostctlEngine;
const AssetEntry = ghostctl.AssetEntry;
const AssetKind = ghostctl.AssetKind;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const home = init.environ_map.get("HOME") orelse "/tmp";

    var engine = try GhostctlEngine.init(allocator, io, home);
    defer engine.deinit();

    var shaders = try engine.scanAssets(io, .shader);
    defer {
        for (shaders.items) |item| item.deinit(allocator);
        shaders.deinit(allocator);
    }

    var themes = try engine.scanAssets(io, .theme);
    defer {
        for (themes.items) |item| item.deinit(allocator);
        themes.deinit(allocator);
    }

    // Parse optional CLI flags (--init, --shader <name>, --theme <name>)
    var args_iter = try init.minimal.args.iterateAllocator(allocator);
    defer args_iter.deinit();
    _ = args_iter.skip(); // skip binary name

    if (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "--init")) {
            try engine.ensureGhosttyConfigWired(io);
            writeStdout(io, "\x1b[1;35m[ghostctl]\x1b[0m Wired ~/.config/ghostty/config pointers.\n");
            return;
        } else if (std.mem.eql(u8, arg, "--shader")) {
            const target = args_iter.next() orelse return error.MissingShaderArgument;
            try applyByName(&engine, io, shaders.items, target);
            return;
        } else if (std.mem.eql(u8, arg, "--theme")) {
            const target = args_iter.next() orelse return error.MissingThemeArgument;
            try applyByName(&engine, io, themes.items, target);
            return;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printUsage(io);
            return;
        }
    }

    // Ensure ~/.config/ghostty/config points to ghostctl's active symlinks
    try engine.ensureGhosttyConfigWired(io);

    if (shaders.items.len == 0 and themes.items.len == 0) {
        writeStdout(io, "No shaders or themes found in Ghostctl (/shaders or /theme).\n");
        return;
    }

    // Enter POSIX Raw Mode for instant keypress handling
    const stdin_file = std.Io.File.stdin();
    const stdin_fd = stdin_file.handle;
    const original_termios = try posix.tcgetattr(stdin_fd);
    var raw_termios = original_termios;
    raw_termios.lflag.ICANON = false;
    raw_termios.lflag.ECHO = false;
    try posix.tcsetattr(stdin_fd, .NOW, raw_termios);
    defer posix.tcsetattr(stdin_fd, .NOW, original_termios) catch {};

    writeStdout(io, "\x1b[?25l");
    defer writeStdout(io, "\x1b[?25h\n");

    var active_tab: AssetKind = if (shaders.items.len > 0) .shader else .theme;
    var shader_idx: usize = 0;
    var theme_idx: usize = 0;

    // Preview the initial selection immediately on launch
    try triggerPreview(&engine, io, active_tab, shaders.items, themes.items, shader_idx, theme_idx);

    var running = true;
    while (running) {
        const current_list = if (active_tab == .shader) shaders.items else themes.items;
        const current_idx = if (active_tab == .shader) shader_idx else theme_idx;

        renderUi(io, active_tab, shaders.items.len, themes.items.len, current_list, current_idx);

        var key_buf: [3]u8 = undefined;
        const n = try stdin_file.readStreaming(io, &.{&key_buf});

        if (n == 1) {
            switch (key_buf[0]) {
                '\r', '\n' => running = false,
                'q', 3 => running = false,
                '\t' => {
                    active_tab = if (active_tab == .shader) .theme else .shader;
                    try triggerPreview(&engine, io, active_tab, shaders.items, themes.items, shader_idx, theme_idx);
                },
                'c' => {
                    try engine.clearAsset(io, active_tab);
                },
                else => {},
            }
        } else if (n == 3 and key_buf[0] == 27 and key_buf[1] == '[') {
            switch (key_buf[2]) {
                'A' => { // Up Arrow
                    if (active_tab == .shader and shader_idx > 0) {
                        shader_idx -= 1;
                        try engine.applyAsset(io, shaders.items[shader_idx]);
                    } else if (active_tab == .theme and theme_idx > 0) {
                        theme_idx -= 1;
                        try engine.applyAsset(io, themes.items[theme_idx]);
                    }
                },
                'B' => { // Down Arrow
                    if (active_tab == .shader and shader_idx + 1 < shaders.items.len) {
                        shader_idx += 1;
                        try engine.applyAsset(io, shaders.items[shader_idx]);
                    } else if (active_tab == .theme and theme_idx + 1 < themes.items.len) {
                        theme_idx += 1;
                        try engine.applyAsset(io, themes.items[theme_idx]);
                    }
                },
                'C', 'D' => { // Right / Left Arrow switches category tab
                    active_tab = if (active_tab == .shader) .theme else .shader;
                    try triggerPreview(&engine, io, active_tab, shaders.items, themes.items, shader_idx, theme_idx);
                },
                else => {},
            }
        }
    }

    var summary_buf: [512]u8 = undefined;
    const shader_name = if (shaders.items.len > 0) shaders.items[shader_idx].name else "none";
    const theme_name = if (themes.items.len > 0) themes.items[theme_idx].name else "none";
    const summary = std.fmt.bufPrint(
        &summary_buf,
        "\n\x1b[1;31m[+] Active Shader:\x1b[0m \x1b[1;35m{s}\x1b[0m  |  \x1b[1;31mActive Theme:\x1b[0m \x1b[1;35m{s}\x1b[0m\n",
        .{ shader_name, theme_name },
    ) catch "";
    writeStdout(io, summary);
}

fn triggerPreview(
    engine: *GhostctlEngine,
    io: std.Io,
    tab: AssetKind,
    shaders: []const AssetEntry,
    themes: []const AssetEntry,
    shader_idx: usize,
    theme_idx: usize,
) !void {
    if (tab == .shader and shaders.len > 0) {
        try engine.applyAsset(io, shaders[shader_idx]);
    } else if (tab == .theme and themes.len > 0) {
        try engine.applyAsset(io, themes[theme_idx]);
    }
}

fn applyByName(engine: *GhostctlEngine, io: std.Io, list: []const AssetEntry, query: []const u8) !void {
    for (list) |item| {
        if (std.mem.eql(u8, item.name, query) or std.mem.startsWith(u8, item.name, query)) {
            try engine.applyAsset(io, item);
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "\x1b[1;35m[ghostctl]\x1b[0m Applied: {s}\n", .{item.name}) catch "";
            writeStdout(io, msg);
            return;
        }
    }
    writeStdout(io, "\x1b[1;31m[ghostctl]\x1b[0m Asset not found.\n");
}

fn renderUi(
    io: std.Io,
    tab: AssetKind,
    shader_count: usize,
    theme_count: usize,
    list: []const AssetEntry,
    selected: usize,
) void {
    var out_buf: [8192]u8 = undefined;
    var pos: usize = 0;

    appendStr(&out_buf, &pos, "\x1b[2J\x1b[H");
    appendStr(&out_buf, &pos, "\x1b[1;35m=== Ghostctl Live Previewer (Unixcraft-Studios) ===\x1b[0m\n");

    if (tab == .shader) {
        appendFmt(&out_buf, &pos, "  \x1b[1;31m[ Shaders ({d}) ]\x1b[0m    \x1b[90mThemes ({d})\x1b[0m\n", .{ shader_count, theme_count });
    } else {
        appendFmt(&out_buf, &pos, "  \x1b[90mShaders ({d})\x1b[0m    \x1b[1;31m[ Themes ({d}) ]\x1b[0m\n", .{ shader_count, theme_count });
    }

    appendStr(&out_buf, &pos, "\x1b[90m[↑/↓] Preview | [Tab/←/→] Switch Category | [c] Clear | [Enter] Confirm\x1b[0m\n\n");

    if (list.len == 0) {
        appendStr(&out_buf, &pos, "  \x1b[90m(No files found in directory)\x1b[0m\n");
    } else {
        for (list, 0..) |item, i| {
            if (i == selected) {
                appendFmt(&out_buf, &pos, "\x1b[1;31m > {s}  (LIVE)\x1b[0m\n", .{item.name});
            } else {
                appendFmt(&out_buf, &pos, "   {s}\n", .{item.name});
            }
        }
    }

    writeStdout(io, out_buf[0..pos]);
}

fn appendStr(buf: []u8, pos: *usize, s: []const u8) void {
    const remaining = buf.len - pos.*;
    const n = @min(remaining, s.len);
    @memcpy(buf[pos.* .. pos.* + n], s[0..n]);
    pos.* += n;
}

fn appendFmt(buf: []u8, pos: *usize, comptime fmt: []const u8, args: anytype) void {
    const slice = std.fmt.bufPrint(buf[pos.*..], fmt, args) catch return;
    pos.* += slice.len;
}

fn printUsage(io: std.Io) void {
    writeStdout(
        io,
        \\Usage: ghostctl [options]
        \\
        \\  (no args)          Launch interactive live previewer for /shaders and /theme
        \\  --init             Wire pointer directives into ~/.config/ghostty/config
        \\  --shader <name>    Apply shader directly and reload Ghostty via SIGUSR2
        \\  --theme <name>     Apply theme directly and reload Ghostty via SIGUSR2
        \\
    );
}

fn writeStdout(io: std.Io, bytes: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, bytes) catch {};
}
