const std = @import("std");

pub const AssetKind = enum {
    shader,
    theme,
};

pub const AssetEntry = struct {
    name: []const u8,
    full_path: []const u8,
    kind: AssetKind,

    pub fn deinit(self: AssetEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        allocator.free(self.full_path);
    }
};

pub const GhostctlEngine = struct {
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    ghostty_config_dir: []const u8,
    state_dir: []const u8,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, home_dir: []const u8) !GhostctlEngine {
        const ghostty_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "ghostty" });
        errdefer allocator.free(ghostty_dir);

        const state_dir = try std.fs.path.join(allocator, &.{ ghostty_dir, "ghostctl" });
        errdefer allocator.free(state_dir);

        // Prefer CWD if running inside the Ghostctl repository; otherwise fall back to ~/.config/ghostty/Ghostctl
        const cwd_path = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
        errdefer allocator.free(cwd_path);

        const has_local_shaders = blk: {
            var d = std.Io.Dir.cwd().openDir(io, "shaders", .{}) catch break :blk false;
            d.close(io);
            break :blk true;
        };

        const repo_root = if (has_local_shaders)
            cwd_path
        else blk: {
            allocator.free(cwd_path);
            break :blk try std.fs.path.join(allocator, &.{ ghostty_dir, "Ghostctl" });
        };

        return .{
            .allocator = allocator,
            .repo_root = repo_root,
            .ghostty_config_dir = ghostty_dir,
            .state_dir = state_dir,
        };
    }

    pub fn deinit(self: *GhostctlEngine) void {
        self.allocator.free(self.repo_root);
        self.allocator.free(self.ghostty_config_dir);
        self.allocator.free(self.state_dir);
    }

    /// Scans flat /shaders (*.glsl) or /theme (/themes) directory in Ghostctl
    pub fn scanAssets(self: *GhostctlEngine, io: std.Io, kind: AssetKind) !std.ArrayList(AssetEntry) {
        // Zig 0.15/0.16 unmanaged ArrayList
        var list: std.ArrayList(AssetEntry) = .empty;
        errdefer {
            for (list.items) |item| item.deinit(self.allocator);
            list.deinit(self.allocator);
        }

        const primary_sub = switch (kind) {
            .shader => "shaders",
            .theme => "theme",
        };

        var repo_dir = std.Io.Dir.openDirAbsolute(io, self.repo_root, .{}) catch return list;
        defer repo_dir.close(io);
        
        var target_sub: []const u8 = primary_sub;
        var asset_dir = repo_dir.openDir(io, primary_sub, .{ .iterate = true }) catch blk: {
            if (kind == .theme) {
                target_sub = "themes";
                break :blk repo_dir.openDir(io, "themes", .{ .iterate = true }) catch return list;
            }
            return list;
        };
        defer asset_dir.close(io);
            
        var iter = asset_dir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .file and entry.kind != .sym_link) continue;
            if (std.mem.startsWith(u8, entry.name, ".")) continue;

            if (kind == .shader and !std.mem.endsWith(u8, entry.name, ".glsl")) continue;
            if (kind == .theme and std.mem.eql(u8, entry.name, "README.md")) continue;

            const full_path = try std.fs.path.join(
                self.allocator,
                &.{ self.repo_root, target_sub, entry.name },
            );

            try list.append(self.allocator, .{
                .name = try self.allocator.dupe(u8, entry.name),
                .full_path = full_path,
                .kind = kind,
            });
        }

        std.mem.sort(AssetEntry, list.items, {}, struct {
            fn lessThan(_: void, a: AssetEntry, b: AssetEntry) bool {
                return std.mem.order(u8, a.name, b.name) == .lt;
            }
        }.lessThan);

        return list;
    }

    /// Atomically updates active-shader.glsl or active-theme.conf and triggers Ghostty SIGUSR2
    pub fn applyAsset(self: *GhostctlEngine, io: std.Io, asset: AssetEntry) !void {
        try self.ensureStateDir(io);

        var state = try std.Io.Dir.openDirAbsolute(io, self.state_dir, .{});
        defer state.close(io);

        const link_name = switch (asset.kind) {
            .shader => "active-shader.glsl",
            .theme => "active-theme.conf",
        };

        state.deleteFile(io, link_name) catch {};
        try state.symLink(io, asset.full_path, link_name, .{});

        self.reloadGhostty(io);
    }

    /// Clears the active shader or theme pointer with an empty file so Ghostty reverts cleanly
    pub fn clearAsset(self: *GhostctlEngine, io: std.Io, kind: AssetKind) !void {
        try self.ensureStateDir(io);

        var state = try std.Io.Dir.openDirAbsolute(io, self.state_dir, .{});
        defer state.close(io);

        const link_name = switch (kind) {
            .shader => "active-shader.glsl",
            .theme => "active-theme.conf",
        };

        state.deleteFile(io, link_name) catch {};
        try state.writeFile(io, .{ .sub_path = link_name, .data = "" });

        self.reloadGhostty(io);
    }

    /// One-time setup: ensures ~/.config/ghostty/config points to ghostctl's active pointers
    pub fn ensureGhosttyConfigWired(self: *GhostctlEngine, io: std.Io) !void {
        try self.ensureStateDir(io);

        var cfg_dir = try std.Io.Dir.openDirAbsolute(io, self.ghostty_config_dir, .{});
        defer cfg_dir.close(io);

        const existing = cfg_dir.readFileAlloc(io, "config", self.allocator, .unlimited) catch "";
        defer if (existing.len > 0) self.allocator.free(existing);

        const shader_directive = "custom-shader = ghostctl/active-shader.glsl";
        const theme_directive = "config-file = ?ghostctl/active-theme.conf";

        const has_shader = std.mem.indexOf(u8, existing, "ghostctl/active-shader.glsl") != null;
        const has_theme = std.mem.indexOf(u8, existing, "ghostctl/active-theme.conf") != null;

        if (has_shader and has_theme) return;

        var updated: std.ArrayList(u8) = .empty;
        defer updated.deinit(self.allocator);

        try updated.appendSlice(self.allocator, existing);
        if (existing.len > 0 and existing[existing.len - 1] != '\n') {
            try updated.append(self.allocator, '\n');
        }

        try updated.appendSlice(self.allocator, "\n# Managed by Ghostctl (Unixcraft-Studios)\n");
        if (!has_shader) {
            try updated.appendSlice(self.allocator, shader_directive ++ "\n");
        }
        if (!has_theme) {
            try updated.appendSlice(self.allocator, theme_directive ++ "\n");
        }

        try cfg_dir.writeFile(io, .{ .sub_path = "config", .data = updated.items });
    }

    fn ensureStateDir(self: *GhostctlEngine, io: std.Io) !void {
        var cfg_dir = std.Io.Dir.openDirAbsolute(io, self.ghostty_config_dir, .{}) catch |err| switch (err) {
            error.FileNotFound => blk: {
                try std.Io.Dir.cwd().createDirPath(io, self.ghostty_config_dir);
                break :blk try std.Io.Dir.openDirAbsolute(io, self.ghostty_config_dir, .{});
            },
            else => return err,
        };
        defer cfg_dir.close(io);

        cfg_dir.createDir(io, "ghostctl", .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    /// Send kill signal to Ghostty instances for no hands hot reloading
    fn reloadGhostty(self: *GhostctlEngine, io: std.Io) void {
        const res = std.process.run(self.allocator, io, .{
            .argv = &.{ "pkill", "-USR2", "-x", "ghostty" },
        }) catch return;
        self.allocator.free(res.stdout);
        self.allocator.free(res.stderr);
    }
};
