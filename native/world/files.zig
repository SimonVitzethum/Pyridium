//! Dateien, wie Welt und Zwischenspeicher sie brauchen: lesen und schreiben an einer Stelle, einblenden,
//! ersetzen. Namen sind UTF-8. Andere dürfen jede Datei nebenher lesen, schreiben und löschen.

const builtin = @import("builtin");
const std = @import("std");
const c = std.c;
const windows = @import("builtin").os.tag == .windows;

const w = struct {
    const Handle = *anyopaque;
    const invalid: usize = std.math.maxInt(usize);
    const Overlapped = extern struct { internal: usize = 0, internal_high: usize = 0, from: u64, event: ?Handle = null };
    const Attributes = extern struct { attributes: u32, created: [2]u32, read: [2]u32, written: [2]u32, size_high: u32, size_low: u32 };
    extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?Handle) callconv(.winapi) usize;
    extern "kernel32" fn CloseHandle(Handle) callconv(.winapi) c_int;
    extern "kernel32" fn ReadFile(Handle, [*]u8, u32, *u32, ?*Overlapped) callconv(.winapi) c_int;
    extern "kernel32" fn WriteFile(Handle, [*]const u8, u32, *u32, ?*Overlapped) callconv(.winapi) c_int;
    extern "kernel32" fn SetFilePointerEx(Handle, i64, ?*i64, u32) callconv(.winapi) c_int;
    extern "kernel32" fn SetEndOfFile(Handle) callconv(.winapi) c_int;
    extern "kernel32" fn GetFileSizeEx(Handle, *i64) callconv(.winapi) c_int;
    extern "kernel32" fn GetFileAttributesExW([*:0]const u16, u32, *Attributes) callconv(.winapi) c_int;
    extern "kernel32" fn MoveFileExW([*:0]const u16, [*:0]const u16, u32) callconv(.winapi) c_int;
    const Found = extern struct { attributes: u32, times: [6]u32, size: [2]u32, spare: [2]u32, name: [260]u16, short: [14]u16 };
    extern "kernel32" fn FindFirstFileW([*:0]const u16, *Found) callconv(.winapi) usize;
    extern "kernel32" fn FindNextFileW(usize, *Found) callconv(.winapi) c_int;
    extern "kernel32" fn FindClose(usize) callconv(.winapi) c_int;
    extern "kernel32" fn DeleteFileW([*:0]const u16) callconv(.winapi) c_int;
    extern "kernel32" fn CreateFileMappingW(Handle, ?*anyopaque, u32, u32, u32, ?[*:0]const u16) callconv(.winapi) ?Handle;
    extern "kernel32" fn MapViewOfFile(Handle, u32, u32, u32, usize) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn UnmapViewOfFile(*const anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn GetSystemTimeAsFileTime(*u64) callconv(.winapi) void;
    extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) c_int;
    extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) c_int;
    extern "kernel32" fn Sleep(u32) callconv(.winapi) void;

    /// Der Name in UTF-16; null, wenn er zu lang oder kaputt ist
    fn wide(buf: *[4200:0]u16, name: [:0]const u8) ?[*:0]const u16 {
        if (name.len > buf.len) return null;
        const n = std.unicode.utf8ToUtf16Le(buf, name) catch return null;
        buf[n] = 0;
        return buf;
    }
    fn open(name: [:0]const u8, access: u32, share: u32, how: u32) ?File {
        var buf: [4200:0]u16 = undefined;
        const h = CreateFileW(wide(&buf, name) orelse return null, access, share, null, how, 0x80, null);
        return if (h == invalid) null else .{ .f = @ptrFromInt(h) };
    }
};

pub const File = struct {
    f: if (windows) w.Handle else c_int,

    /// Zum Lesen; null, wenn es sie nicht gibt
    pub fn open(name: [:0]const u8) ?File {
        if (windows) return w.open(name, 0x8000_0000, 7, 3);
        const f = c.open(name, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        return if (f < 0) null else .{ .f = f };
    }
    /// Zum Lesen und Schreiben, neu angelegt, wenn nötig; null auch, wenn sie schon jemand so geöffnet hat
    pub fn alone(name: [:0]const u8) ?File {
        if (windows) return w.open(name, 0xc000_0000, 0, 4);
        const f = c.open(name, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, @as(c.mode_t, 0o644));
        if (f < 0) return null;
        if (c.flock(f, 2 | 4) == 0) return .{ .f = f };
        _ = c.close(f);
        return null;
    }
    /// Leer zum Schreiben
    pub fn create(name: [:0]const u8) ?File {
        if (windows) return w.open(name, 0x4000_0000, 1, 2);
        const f = c.open(name, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, @as(c.mode_t, 0o644));
        return if (f < 0) null else .{ .f = f };
    }
    pub fn close(q: File) void {
        _ = if (windows) w.CloseHandle(q.f) else c.close(q.f);
    }
    /// So viele Bytes wie da sind, höchstens `to.len`
    pub fn read(q: File, to: []u8, from: u64) usize {
        var n: usize = 0;
        while (n < to.len) {
            if (windows) {
                var o = w.Overlapped{ .from = from + n };
                var got: u32 = 0;
                if (w.ReadFile(q.f, to.ptr + n, @intCast(@min(to.len - n, 1 << 30)), &got, &o) == 0 or got == 0) break;
                n += got;
            } else {
                const got = c.pread(q.f, to.ptr + n, to.len - n, @intCast(from + n));
                if (got <= 0) break;
                n += @intCast(got);
            }
        }
        return n;
    }
    pub fn write(q: File, x: []const u8, at: u64) bool {
        var n: usize = 0;
        while (n < x.len) {
            if (windows) {
                var o = w.Overlapped{ .from = at + n };
                var put: u32 = 0;
                if (w.WriteFile(q.f, x.ptr + n, @intCast(@min(x.len - n, 1 << 30)), &put, &o) == 0 or put == 0) return false;
                n += put;
            } else {
                const put = c.pwrite(q.f, x.ptr + n, x.len - n, @intCast(at + n));
                if (put <= 0) return false;
                n += @intCast(put);
            }
        }
        return true;
    }
    pub fn cut(q: File, size: u64) bool {
        if (windows) return w.SetFilePointerEx(q.f, @intCast(size), null, 0) != 0 and w.SetEndOfFile(q.f) != 0;
        return c.ftruncate(q.f, @intCast(size)) == 0;
    }
    pub fn length(q: File) ?u64 {
        var n: i64 = -1;
        if (windows) {
            if (w.GetFileSizeEx(q.f, &n) == 0) return null;
        } else n = c.lseek(q.f, 0, c.SEEK.END);
        return if (n < 0) null else @intCast(n);
    }
};

pub const page = std.heap.page_size_min;
/// Blendet eine Datei zum Lesen ein; die Seiten gehören dem Dateispeicher des Systems
pub fn map(q: File, size: usize) ?[]align(page) const u8 {
    if (windows) {
        const m = w.CreateFileMappingW(q.f, null, 2, 0, 0, null) orelse return null;
        defer _ = w.CloseHandle(m);
        return @as([*]align(page) const u8, @ptrCast(@alignCast(w.MapViewOfFile(m, 4, 0, 0, size) orelse return null)))[0..size];
    }
    const got = c.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, q.f, 0);
    return if (got == c.MAP_FAILED) null else @as([*]align(page) const u8, @ptrCast(@alignCast(got)))[0..size];
}
pub fn unmap(m: []align(page) const u8) void {
    _ = if (windows) w.UnmapViewOfFile(m.ptr) else c.munmap(@constCast(m.ptr), m.len);
}

/// Setzt `from` an die Stelle von `to`
pub fn replace(from: [:0]const u8, to: [:0]const u8) bool {
    if (!windows) return c.rename(from, to) == 0;
    var a: [4200:0]u16 = undefined;
    var b: [4200:0]u16 = undefined;
    return w.MoveFileExW(w.wide(&a, from) orelse return false, w.wide(&b, to) orelse return false, 1) != 0;
}
pub fn remove(name: [:0]const u8) void {
    if (!windows) {
        _ = c.unlink(name);
        return;
    }
    var a: [4200:0]u16 = undefined;
    _ = w.DeleteFileW(w.wide(&a, name) orelse return);
}

/// Alle Regionen `r.<x>.<z>.mca` eines Ordners
pub fn list(gpa: std.mem.Allocator, folder: []const u8, out: *std.ArrayList([2]i32)) !void {
    var path: [4200]u8 = undefined;
    if (windows) {
        var a: [4200:0]u16 = undefined;
        var x: w.Found = undefined;
        const h = w.FindFirstFileW(w.wide(&a, try std.fmt.bufPrintSentinel(&path, "{s}/r.*.mca", .{folder}, 0)) orelse return, &x);
        if (h == w.invalid) return;
        defer _ = w.FindClose(h);
        while (true) {
            var text: [260]u8 = undefined;
            const n = std.mem.indexOfScalar(u16, &x.name, 0) orelse x.name.len;
            for (text[0..n], x.name[0..n]) |*t, q| t.* = if (q < 128) @intCast(q) else 0;
            if (regionOf(text[0..n])) |r| try out.append(gpa, r);
            if (w.FindNextFileW(h, &x) == 0) return;
        }
    }
    const d = c.opendir(try std.fmt.bufPrintSentinel(&path, "{s}", .{folder}, 0)) orelse return;
    defer _ = c.closedir(d);
    while (c.readdir(d)) |e| if (regionOf(std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&e.name)), 0))) |r| try out.append(gpa, r);
}
fn regionOf(text: []const u8) ?[2]i32 {
    var it = std.mem.splitScalar(u8, text, '.');
    if (!std.mem.eql(u8, it.first(), "r")) return null;
    const x = std.fmt.parseInt(i32, it.next() orelse return null, 10) catch return null;
    const z = std.fmt.parseInt(i32, it.next() orelse return null, 10) catch return null;
    if (!std.mem.eql(u8, it.next() orelse return null, "mca") or it.next() != null) return null;
    // die Welt endet bei 30 Millionen Blöcken; alles andere ist keine Region
    return if (@max(@abs(x), @abs(z)) > 1 << 16) null else .{ x, z };
}
test "Namen von Regionen" {
    try std.testing.expectEqual([2]i32{ -3, 12 }, regionOf("r.-3.12.mca").?);
    for ([_][]const u8{ "r.1.mca", "r.1.2.mcc", "q.1.2.mca", "r.1.2.mca.alt", "r.99999999.2.mca" }) |t| try std.testing.expect(regionOf(t) == null);
}

/// Zeit der letzten Änderung und Größe; null, wenn es sie nicht gibt
pub fn stamp(name: [:0]const u8) ?[3]i64 {
    if (windows) {
        var a: [4200:0]u16 = undefined;
        var x: w.Attributes = undefined;
        if (w.GetFileAttributesExW(w.wide(&a, name) orelse return null, 0, &x) == 0) return null;
        return .{ x.written[1], x.written[0], @bitCast(@as(u64, x.size_high) << 32 | x.size_low) };
    }
    const l = std.os.linux;
    var st: l.Statx = undefined;
    if (@as(isize, @bitCast(l.statx(l.AT.FDCWD, name, 0, .{ .MTIME = true, .SIZE = true }, &st))) < 0) return null;
    return .{ @intCast(st.mtime.sec), st.mtime.nsec, @bitCast(st.size) };
}

/// Millisekunden einer Uhr, die nie springt
pub fn now() f64 {
    if (windows) {
        var f: i64 = 1;
        var t: i64 = 0;
        _ = w.QueryPerformanceFrequency(&f);
        _ = w.QueryPerformanceCounter(&t);
        return @as(f64, @floatFromInt(t)) * 1e3 / @as(f64, @floatFromInt(f));
    }
    var t: c.timespec = undefined;
    _ = c.clock_gettime(.MONOTONIC, &t);
    return @as(f64, @floatFromInt(t.sec)) * 1e3 + @as(f64, @floatFromInt(t.nsec)) * 1e-6;
}
/// Eine Zahl, die bei jedem Aufruf anders ist
pub fn chance() u64 {
    if (windows) {
        var t: u64 = 0;
        var n: i64 = 0;
        w.GetSystemTimeAsFileTime(&t);
        _ = w.QueryPerformanceCounter(&n);
        return std.hash.Wyhash.hash(@bitCast(n), std.mem.asBytes(&t));
    }
    var t: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &t);
    return std.hash.Wyhash.hash(@bitCast(@as(i64, t.nsec)), std.mem.asBytes(&t.sec));
}
/// Wartet auf eine Sperre. Wer sie hält, ist vielleicht verdrängt, und zwar von uns: dann hilft nur, Platz zu machen
pub fn seize(m: *std.atomic.Mutex) void {
    var n: u32 = 0;
    while (!m.tryLock()) : (n += 1) {
        if (n < 64) {
            std.atomic.spinLoopHint();
        } else if (windows) {
            w.Sleep(@intFromBool(n > 80));
        } else _ = c.nanosleep(&.{ .sec = 0, .nsec = 20_000 }, null);
    }
}
pub fn sleep(ms: u32) void {
    if (windows) return w.Sleep(ms);
    _ = c.nanosleep(&.{ .sec = 0, .nsec = @as(i64, ms) * 1_000_000 }, null);
}

test "schreiben, ersetzen, einblenden, kürzen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var x: [256]u8 = undefined;
    var y: [256]u8 = undefined;
    const a = try std.fmt.bufPrintSentinel(&x, ".zig-cache/tmp/{s}/ä b", .{tmp.sub_path}, 0);
    const b = try std.fmt.bufPrintSentinel(&y, ".zig-cache/tmp/{s}/ö", .{tmp.sub_path}, 0);
    try std.testing.expect(stamp(a) == null and File.open(a) == null);
    for ([_][]const u8{ "alt", "neuer" }) |text| {
        const f = File.create(a).?;
        try std.testing.expect(f.write(text, 0));
        f.close();
        try std.testing.expect(replace(a, b));
    }
    try std.testing.expect(stamp(a) == null);
    try std.testing.expectEqual(5, stamp(b).?[2]);
    {
        const f = File.open(b).?;
        defer f.close();
        const m = map(f, 5).?;
        defer unmap(m);
        try std.testing.expectEqualStrings("neuer", m);
    }
    const f = File.alone(b).?;
    try std.testing.expect(File.alone(b) == null);
    var got: [8]u8 = undefined;
    try std.testing.expectEqual(4, f.read(&got, 1));
    try std.testing.expect(f.cut(2) and f.length().? == 2);
    f.close();
    remove(b);
    try std.testing.expect(stamp(b) == null);
}
/// Dieser Faden läuft nur nebenher: Er rechnet auf allen Kernen, weicht aber dem Bild
pub fn gentle(level: i32) void {
    if (builtin.os.tag == .linux) {
        yield(0, level); // beides gilt unter Linux je Faden
    } else if (builtin.os.tag == .windows) {
        const F = struct {
            extern "kernel32" fn GetCurrentThread() callconv(.winapi) *anyopaque;
            extern "kernel32" fn SetThreadPriority(t: *anyopaque, p: c_int) callconv(.winapi) c_int;
        };
        _ = F.SetThreadPriority(F.GetCurrentThread(), -2);
    }
}
/// Auf diesen Faden wartet das Bild: Vorrang, soweit das System es erlaubt, und kurze Zeitscheiben, damit er
/// nach dem Aufwachen gleich an die Reihe kommt. Immer wieder: Ruft ein Faden zum ersten Mal Java, stellt die JVM ihn
/// zurück auf den gewöhnlichen Rang. Dasselbe gilt für `gentle`
pub fn urgent() void {
    if (builtin.os.tag == .linux) {
        if (linux.syscall2(.getpriority, 0, 0) != given) given = hasten(0);
    } else if (builtin.os.tag == .windows) {
        const F = struct {
            extern "kernel32" fn GetCurrentThread() callconv(.winapi) *anyopaque;
            extern "kernel32" fn SetThreadPriority(t: *anyopaque, p: c_int) callconv(.winapi) c_int;
        };
        _ = F.SetThreadPriority(F.GetCurrentThread(), 1);
    }
}
threadlocal var given: usize = 0; // der Rang, wie ihn `getpriority` nennt
fn hasten(thread: usize) usize {
    const Attr = extern struct { size: u32 = 48, policy: u32 = 0, flags: u64 = 0, nice: i32, priority: u32 = 0, runtime: u64, deadline: u64 = 0, period: u64 = 0 };
    var level: i32 = -10;
    while (level <= 0) : (level += 2) {
        const a = Attr{ .nice = level, .runtime = 500_000 };
        if (linux.syscall3(.sched_setattr, thread, @intFromPtr(&a), 0) == 0) break;
    }
    return linux.syscall2(.getpriority, 0, thread);
}
/// Name dieses Fadens, wie ihn Werkzeuge zeigen
pub fn title(text: [*:0]const u8) void {
    if (builtin.os.tag == .linux) _ = linux.prctl(@backingInt(linux.PR.SET_NAME), @intFromPtr(text), 0, 0, 0);
}
fn yield(thread: usize, level: i32) void {
    _ = linux.syscall3(.setpriority, 0, thread, @as(usize, @intCast(level)));
}
const linux = std.os.linux;
fn read(path: [*:0]const u8, buf: []u8) []const u8 {
    const f = linux.syscall4(.openat, @bitCast(@as(isize, linux.AT.FDCWD)), @intFromPtr(path), 0, 0);
    if (@as(isize, @bitCast(f)) < 0) return "";
    defer _ = linux.syscall1(.close, f);
    const n: isize = @bitCast(linux.syscall3(.read, f, @intFromPtr(buf.ptr), buf.len));
    return if (n <= 0) "" else buf[0..@intCast(n)];
}

/// Auch die Helfer des Spiels weichen dem Bild: Chunks erzeugen, Dateien lesen, Code übersetzen. Der Server selbst
/// und die Speicherbereinigung nicht, auf die wartet das Bild. Die Fäden kommen und gehen, also immer wieder.
pub fn calm() void {
    if (builtin.os.tag != .linux) return;
    const S = struct {
        var once: std.atomic.Value(bool) = .init(false);
        fn run() void {
            var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
            while (true) {
                pass(&seen);
                const t = linux.timespec{ .sec = 1, .nsec = 0 };
                _ = linux.syscall2(.nanosleep, @intFromPtr(&t), 0);
            }
        }
        fn pass(seen: *std.AutoHashMapUnmanaged(u32, void)) void {
            const d = linux.syscall4(.openat, @bitCast(@as(isize, linux.AT.FDCWD)), @intFromPtr("/proc/self/task"), 0o200000, 0); // O_DIRECTORY
            if (@as(isize, @bitCast(d)) < 0) return;
            defer _ = linux.syscall1(.close, d);
            var buf: [8192]u8 align(8) = undefined;
            while (true) {
                const n: isize = @bitCast(linux.syscall3(.getdents64, d, @intFromPtr(&buf), buf.len));
                if (n <= 0) return;
                var at: usize = 0;
                while (at < @as(usize, @intCast(n))) {
                    const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], .little);
                    const name = std.mem.sliceTo(buf[at + 19 .. at + len], 0);
                    at += len;
                    const id = std.fmt.parseInt(u32, name, 10) catch continue;
                    if (seen.contains(id)) continue;
                    var b: [64]u8 = undefined;
                    var text: [32]u8 = undefined;
                    const comm = read(std.fmt.bufPrintSentinel(&b, "/proc/self/task/{d}/comm", .{id}, 0) catch continue, &text);
                    // Auf diese wartet das Bild
                    for ([_][]const u8{ "GC Thread", "VM Thread", "Pyridium-Wesen" }) |k| if (std.mem.startsWith(u8, comm, k)) {
                        _ = hasten(id);
                        seen.put(std.heap.smp_allocator, id, {}) catch {};
                    };
                    if (std.mem.eql(u8, comm, "Server thread")) { // startet vielleicht der Bildfaden, dann erbt er dessen Vorrang
                        yield(id, 0);
                        seen.put(std.heap.smp_allocator, id, {}) catch {};
                    }
                    for ([_][]const u8{ "Worker-", "IO-Worker-", "C1 Compiler", "C2 Compiler", "ForkJoinPool", "Download-" }) |k| if (std.mem.startsWith(u8, comm, k)) {
                        yield(id, if (std.mem.startsWith(u8, comm, "Worker-Pyridgen")) 10 else 5);
                        seen.put(std.heap.smp_allocator, id, {}) catch {};
                        break;
                    };
                }
            }
        }
    };
    if (S.once.swap(true, .monotonic)) return;
    (std.Thread.spawn(.{}, S.run, .{}) catch return).detach();
}
