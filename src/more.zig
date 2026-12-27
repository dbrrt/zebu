const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const ops = @import("ops.zig");
const bitmap = @import("bitmap.zig");
const Allocator = std.mem.Allocator;

pub fn windowSum(df: DataFrame, value: []const u8, partition: []const u8) Error!Series {
    const values = (try df.column(value)).*;
    const keys = (try df.column(partition)).*;
    if (values.dtype != .i64) return error.TypeMismatch;
    const hash = @import("hash.zig");
    if (keys.dtype == .utf8 and keys.valid == null) {
        var map = try hash.Utf8Map.init(df.allocator, 128);
        defer map.deinit();
        var sums: std.ArrayList(i64) = .empty;
        defer sums.deinit(df.allocator);
        var r: usize = 0;
        while (r < df.height) : (r += 1) {
            const k = keys.data.utf8.get(r);
            const add: i64 = if (values.isNull(r)) 0 else values.data.i64[r];
            if (map.get(k)) |gid| {
                sums.items[gid] = std.math.add(i64, sums.items[gid], add) catch return error.Overflow;
            } else {
                _ = try map.put(k, @intCast(sums.items.len));
                try sums.append(df.allocator, add);
            }
        }
        const out = try df.allocator.alloc(i64, df.height);
        r = 0;
        while (r < df.height) : (r += 1) {
            out[r] = sums.items[map.get(keys.data.utf8.get(r)).?];
        }
        return .{ .allocator = df.allocator, .name = try df.allocator.dupe(u8, value), .dtype = .i64, .len = df.height, .valid = null, .data = .{ .i64 = out } };
    }
    var sums: std.StringHashMap(i64) = .init(df.allocator);
    defer {
        var it = sums.keyIterator();
        while (it.next()) |k| df.allocator.free(k.*);
        sums.deinit();
    }
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        const key = try ops.cellKey(keys, r);
        const gop = try sums.getOrPut(key);
        if (gop.found_existing) df.allocator.free(key);
        const add: i64 = if (values.isNull(r)) 0 else values.data.i64[r];
        if (gop.found_existing) gop.value_ptr.* = std.math.add(i64, gop.value_ptr.*, add) catch return error.Overflow else gop.value_ptr.* = add;
    }
    const out = try df.allocator.alloc(i64, df.height);
    defer df.allocator.free(out);
    r = 0;
    while (r < df.height) : (r += 1) {
        const key = try ops.cellKey(keys, r);
        defer df.allocator.free(key);
        out[r] = sums.get(key) orelse 0;
    }
    return Series.fromI64(df.allocator, value, out);
}

pub fn rollingMean(series: Series, window: usize) Error!Series {
    if (series.dtype != .i64 and series.dtype != .f64) return error.TypeMismatch;
    const values = try series.allocator.alloc(?f64, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    var sum: f64 = 0;
    var n: usize = 0;
    while (i < series.len) : (i += 1) {
        if (!series.isNull(i)) {
            sum += if (series.dtype == .i64) @floatFromInt(series.data.i64[i]) else series.data.f64[i];
            n += 1;
        }
        if (i >= window) {
            const drop = i - window;
            if (!series.isNull(drop)) {
                sum -= if (series.dtype == .i64) @floatFromInt(series.data.i64[drop]) else series.data.f64[drop];
                n -= 1;
            }
        }
        if (i + 1 < window or n < window) values[i] = null else values[i] = sum / @as(f64, @floatFromInt(n));
    }
    return Series.fromF64Nulls(series.allocator, series.name, values);
}

pub fn fromLists(allocator: Allocator, name: []const u8, lists: []const ?[]const i64) Error!Series {
    var total: usize = 0;
    for (lists) |lst| if (lst) |v| {
        total += v.len;
    };
    const offsets = try allocator.alloc(u32, lists.len + 1);
    errdefer allocator.free(offsets);
    const values = try allocator.alloc(i64, total);
    errdefer allocator.free(values);
    const bits = try bitmap.allocAllValid(allocator, lists.len);
    errdefer allocator.free(bits);
    var any_null = false;
    var at: u32 = 0;
    offsets[0] = 0;
    for (lists, 0..) |lst, i| {
        if (lst) |v| {
            @memcpy(values[at..][0..v.len], v);
            at += @intCast(v.len);
        } else {
            bitmap.setValid(bits, i, false);
            any_null = true;
        }
        offsets[i + 1] = at;
    }
    if (!any_null) allocator.free(bits);
    return .{
        .allocator = allocator,
        .name = try allocator.dupe(u8, name),
        .dtype = .list_i64,
        .len = lists.len,
        .valid = if (any_null) bits else null,
        .data = .{ .list_i64 = .{ .offsets = offsets, .values = values, .child_valid = null } },
    };
}

pub fn explode(df: DataFrame, name: []const u8) Error!DataFrame {
    const col = (try df.column(name)).*;
    if (col.dtype != .list_i64) return error.TypeMismatch;
    var idx: std.ArrayList(usize) = .empty;
    defer idx.deinit(df.allocator);
    var elems: std.ArrayList(?i64) = .empty;
    defer elems.deinit(df.allocator);
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        if (col.isNull(r)) {
            try idx.append(df.allocator, r);
            try elems.append(df.allocator, null);
            continue;
        }
        const start = col.data.list_i64.offsets[r];
        const end = col.data.list_i64.offsets[r + 1];
        if (start == end) continue;
        var k = start;
        while (k < end) : (k += 1) {
            try idx.append(df.allocator, r);
            try elems.append(df.allocator, col.data.list_i64.values[k]);
        }
    }
    var exploded = try df.take(idx.items);
    errdefer exploded.deinit();
    var replacement = try Series.fromI64Nulls(df.allocator, name, elems.items);
    defer replacement.deinit();
    const at = try exploded.columnIndex(name);
    exploded.columns[at].deinit();
    exploded.columns[at] = try replacement.clone();
    return exploded;
}

pub fn asofJoin(left: DataFrame, right: DataFrame, key: []const u8) Error!DataFrame {
    const lk = (try left.column(key)).*;
    const rk = (try right.column(key)).*;
    if (lk.dtype != .i64 or rk.dtype != .i64) return error.TypeMismatch;
    var li = try left.allocator.alloc(usize, left.height);
    defer left.allocator.free(li);
    var ri = try left.allocator.alloc(?usize, left.height);
    defer left.allocator.free(ri);
    var r: usize = 0;
    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        li[i] = i;
        ri[i] = null;
        if (lk.isNull(i)) continue;
        while (r < right.height and !rk.isNull(r) and rk.data.i64[r] <= lk.data.i64[i]) : (r += 1) {}
        if (r > 0) ri[i] = r - 1;
    }
    // reuse join combine by building frames through ops.join? do manual hstack of taken columns
    var left_taken = try left.take(li);
    errdefer left_taken.deinit();
    var cols: std.ArrayList(Series) = .empty;
    defer {
        for (cols.items) |*c| c.deinit();
        cols.deinit(left.allocator);
    }
    for (left_taken.columns) |c| try cols.append(left.allocator, try c.clone());
    left_taken.deinit();
    for (right.columns) |c| {
        if (std.mem.eql(u8, c.name, key)) continue;
        var taken = try takeOptional(c, ri);
        errdefer taken.deinit();
        if (left.column(c.name)) |_| {
            const renamed = try std.fmt.allocPrint(left.allocator, "{s}_right", .{c.name});
            defer left.allocator.free(renamed);
            try taken.rename(renamed);
        } else |_| {}
        try cols.append(left.allocator, taken);
    }
    return DataFrame.init(left.allocator, cols.items);
}

fn takeOptional(col: Series, indices: []const ?usize) Error!Series {
    const values = try col.allocator.alloc(?i64, indices.len);
    defer col.allocator.free(values);
    if (col.dtype != .i64) return error.TypeMismatch;
    for (indices, 0..) |idx, i| {
        values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.i64[r]) else null;
    }
    return Series.fromI64Nulls(col.allocator, col.name, values);
}

pub fn simdAdd(a: Series, b: Series) Error!Series {
    if (a.dtype != .i64 or b.dtype != .i64 or a.len != b.len) return error.TypeMismatch;
    const out = try a.allocator.alloc(i64, a.len);
    defer a.allocator.free(out);
    var i: usize = 0;
    const V = @Vector(2, i64);
    while (i + 2 <= a.len) : (i += 2) {
        const va: V = a.data.i64[i..][0..2].*;
        const vb: V = b.data.i64[i..][0..2].*;
        const sum = va + vb;
        out[i] = sum[0];
        out[i + 1] = sum[1];
        // overflow check scalar
        _ = std.math.add(i64, a.data.i64[i], b.data.i64[i]) catch return error.Overflow;
        _ = std.math.add(i64, a.data.i64[i + 1], b.data.i64[i + 1]) catch return error.Overflow;
    }
    while (i < a.len) : (i += 1) out[i] = std.math.add(i64, a.data.i64[i], b.data.i64[i]) catch return error.Overflow;
    return Series.fromI64(a.allocator, a.name, out);
}

pub fn threadFilter(df: DataFrame, mask: Series, threads: usize) Error!DataFrame {
    if (threads <= 1 or df.height < 2) return ops.filter(df, mask);
    const n = @min(threads, df.height);
    const idx = try df.allocator.alloc(usize, df.height);
    defer df.allocator.free(idx);
    const counts = try df.allocator.alloc(usize, n);
    defer df.allocator.free(counts);
    @memset(counts, 0);
    const flags = try df.allocator.alloc(bool, n);
    defer df.allocator.free(flags);
    @memset(flags, false);
    const Worker = struct {
        mask: Series,
        start: usize,
        end: usize,
        idx: []usize,
        count: *usize,
        ok: *bool,
        fn run(w: @This()) void {
            var nkeep: usize = 0;
            var i = w.start;
            while (i < w.end) : (i += 1) {
                if (!w.mask.isNull(i) and w.mask.data.boolean[i]) {
                    w.idx[w.start + nkeep] = i;
                    nkeep += 1;
                }
            }
            w.count.* = nkeep;
            w.ok.* = true;
        }
    };
    const threads_h = try df.allocator.alloc(?std.Thread, n);
    defer df.allocator.free(threads_h);
    @memset(threads_h, null);
    const chunk = (df.height + n - 1) / n;
    var t: usize = 0;
    while (t < n) : (t += 1) {
        const start = t * chunk;
        const end = @min(start + chunk, df.height);
        threads_h[t] = std.Thread.spawn(.{}, Worker.run, .{Worker{
            .mask = mask,
            .start = start,
            .end = end,
            .idx = idx,
            .count = &counts[t],
            .ok = &flags[t],
        }}) catch blk: {
            Worker.run(.{ .mask = mask, .start = start, .end = end, .idx = idx, .count = &counts[t], .ok = &flags[t] });
            break :blk null;
        };
    }
    t = 0;
    while (t < n) : (t += 1) {
        if (threads_h[t]) |handle| handle.join();
    }
    for (flags) |ok| if (!ok) return error.Compute;
    var total: usize = 0;
    t = 0;
    while (t < n) : (t += 1) {
        const start = t * chunk;
        if (total != start) {
            std.mem.copyForwards(usize, idx[total..][0..counts[t]], idx[start..][0..counts[t]]);
        }
        total += counts[t];
    }
    return df.take(idx[0..total]);
}

pub fn threadReadCsv(allocator: Allocator, text: []const u8, threads: usize) Error!DataFrame {
    if (threads <= 1) return @import("csv.zig").read(allocator, text, .{});
    var start: usize = 0;
    if (text.len >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF) start = 3;
    const header_end = std.mem.indexOfScalar(u8, text[start..], '\n') orelse return @import("csv.zig").read(allocator, text, .{});
    const body = start + header_end + 1;
    const n = @min(threads, 8);
    const parts = try allocator.alloc(DataFrame, n);
    defer allocator.free(parts);
    const flags = try allocator.alloc(bool, n);
    defer allocator.free(flags);
    @memset(flags, false);
    const handles = try allocator.alloc(?std.Thread, n);
    defer allocator.free(handles);
    @memset(handles, null);
    const Worker = struct {
        allocator: Allocator,
        text: []const u8,
        header: []const u8,
        start: usize,
        end: usize,
        out: *DataFrame,
        ok: *bool,
        fn run(w: @This()) void {
            var chunk: std.ArrayList(u8) = .empty;
            defer chunk.deinit(w.allocator);
            chunk.appendSlice(w.allocator, w.header) catch return;
            chunk.appendSlice(w.allocator, w.text[w.start..w.end]) catch return;
            w.out.* = @import("csv.zig").read(w.allocator, chunk.items, .{}) catch return;
            w.ok.* = true;
        }
    };
    const header = text[start .. start + header_end + 1];
    var t: usize = 0;
    while (t < n) : (t += 1) {
        const a = body + (text.len - body) * t / n;
        const b = body + (text.len - body) * (t + 1) / n;
        var s = a;
        var e = b;
        if (t != 0) {
            while (s < text.len and text[s - 1] != '\n') s += 1;
        }
        if (t + 1 != n) {
            while (e < text.len and text[e - 1] != '\n') e += 1;
        } else e = text.len;
        handles[t] = std.Thread.spawn(.{}, Worker.run, .{Worker{
            .allocator = allocator,
            .text = text,
            .header = header,
            .start = s,
            .end = e,
            .out = &parts[t],
            .ok = &flags[t],
        }}) catch blk: {
            Worker.run(.{ .allocator = allocator, .text = text, .header = header, .start = s, .end = e, .out = &parts[t], .ok = &flags[t] });
            break :blk null;
        };
    }
    t = 0;
    while (t < n) : (t += 1) if (handles[t]) |h| h.join();
    for (flags) |ok| if (!ok) return error.Compute;
    defer for (parts) |*p| p.deinit();
    return ops.concat(allocator, parts);
}

pub fn threadGroupSum(df: DataFrame, threads: usize) Error!DataFrame {
    if (threads <= 1 or df.height < 2) {
        return ops.groupBy(df, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
    }
    const n = @min(threads, df.height);
    const parts = try df.allocator.alloc(DataFrame, n);
    defer df.allocator.free(parts);
    const flags = try df.allocator.alloc(bool, n);
    defer df.allocator.free(flags);
    @memset(flags, false);
    const handles = try df.allocator.alloc(?std.Thread, n);
    defer df.allocator.free(handles);
    @memset(handles, null);
    const Worker = struct {
        df: DataFrame,
        start: usize,
        end: usize,
        out: *DataFrame,
        ok: *bool,
        fn run(w: @This()) void {
            const idx = w.df.allocator.alloc(usize, w.end - w.start) catch return;
            defer w.df.allocator.free(idx);
            for (idx, 0..) |*slot, i| slot.* = w.start + i;
            var chunk = w.df.take(idx) catch return;
            defer chunk.deinit();
            w.out.* = ops.groupBy(chunk, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }}) catch return;
            w.ok.* = true;
        }
    };
    const chunk = (df.height + n - 1) / n;
    var t: usize = 0;
    while (t < n) : (t += 1) {
        const start = t * chunk;
        const end = @min(start + chunk, df.height);
        handles[t] = std.Thread.spawn(.{}, Worker.run, .{Worker{
            .df = df,
            .start = start,
            .end = end,
            .out = &parts[t],
            .ok = &flags[t],
        }}) catch blk: {
            Worker.run(.{ .df = df, .start = start, .end = end, .out = &parts[t], .ok = &flags[t] });
            break :blk null;
        };
    }
    t = 0;
    while (t < n) : (t += 1) if (handles[t]) |h| h.join();
    for (flags) |ok| if (!ok) return error.Compute;
    defer for (parts) |*p| p.deinit();
    var merged = try ops.concat(df.allocator, parts);
    defer merged.deinit();
    return ops.groupBy(merged, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
}

pub fn threadJoin(left: DataFrame, right: DataFrame, threads: usize) Error!DataFrame {
    if (threads <= 1 or left.height < 2) return ops.join(left, right, "city", .inner);
    const n = @min(threads, left.height);
    const parts = try left.allocator.alloc(DataFrame, n);
    defer left.allocator.free(parts);
    const flags = try left.allocator.alloc(bool, n);
    defer left.allocator.free(flags);
    @memset(flags, false);
    const handles = try left.allocator.alloc(?std.Thread, n);
    defer left.allocator.free(handles);
    @memset(handles, null);
    const Worker = struct {
        left: DataFrame,
        right: DataFrame,
        start: usize,
        end: usize,
        out: *DataFrame,
        ok: *bool,
        fn run(w: @This()) void {
            const idx = w.left.allocator.alloc(usize, w.end - w.start) catch return;
            defer w.left.allocator.free(idx);
            for (idx, 0..) |*slot, i| slot.* = w.start + i;
            var chunk = w.left.take(idx) catch return;
            defer chunk.deinit();
            w.out.* = ops.join(chunk, w.right, "city", .inner) catch return;
            w.ok.* = true;
        }
    };
    const chunk = (left.height + n - 1) / n;
    var t: usize = 0;
    while (t < n) : (t += 1) {
        const start = t * chunk;
        const end = @min(start + chunk, left.height);
        handles[t] = std.Thread.spawn(.{}, Worker.run, .{Worker{
            .left = left,
            .right = right,
            .start = start,
            .end = end,
            .out = &parts[t],
            .ok = &flags[t],
        }}) catch blk: {
            Worker.run(.{ .left = left, .right = right, .start = start, .end = end, .out = &parts[t], .ok = &flags[t] });
            break :blk null;
        };
    }
    t = 0;
    while (t < n) : (t += 1) if (handles[t]) |h| h.join();
    for (flags) |ok| if (!ok) return error.Compute;
    defer for (parts) |*p| p.deinit();
    return ops.concat(left.allocator, parts);
}

pub fn threadSort(df: DataFrame, threads: usize) Error!DataFrame {
    if (threads <= 1 or df.height < 2) return ops.sort(df, &.{.{ .name = "sold" }});
    const n = @min(threads, df.height);
    const parts = try df.allocator.alloc(DataFrame, n);
    defer df.allocator.free(parts);
    const flags = try df.allocator.alloc(bool, n);
    defer df.allocator.free(flags);
    @memset(flags, false);
    const handles = try df.allocator.alloc(?std.Thread, n);
    defer df.allocator.free(handles);
    @memset(handles, null);
    const Worker = struct {
        df: DataFrame,
        start: usize,
        end: usize,
        out: *DataFrame,
        ok: *bool,
        fn run(w: @This()) void {
            const idx = w.df.allocator.alloc(usize, w.end - w.start) catch return;
            defer w.df.allocator.free(idx);
            for (idx, 0..) |*slot, i| slot.* = w.start + i;
            var chunk = w.df.take(idx) catch return;
            defer chunk.deinit();
            w.out.* = ops.sort(chunk, &.{.{ .name = "sold" }}) catch return;
            w.ok.* = true;
        }
    };
    const chunk = (df.height + n - 1) / n;
    var t: usize = 0;
    while (t < n) : (t += 1) {
        const start = t * chunk;
        const end = @min(start + chunk, df.height);
        handles[t] = std.Thread.spawn(.{}, Worker.run, .{Worker{
            .df = df,
            .start = start,
            .end = end,
            .out = &parts[t],
            .ok = &flags[t],
        }}) catch blk: {
            Worker.run(.{ .df = df, .start = start, .end = end, .out = &parts[t], .ok = &flags[t] });
            break :blk null;
        };
    }
    t = 0;
    while (t < n) : (t += 1) if (handles[t]) |h| h.join();
    for (flags) |ok| if (!ok) return error.Compute;
    defer for (parts) |*p| p.deinit();
    var merged = try ops.concat(df.allocator, parts);
    defer merged.deinit();
    return ops.sort(merged, &.{.{ .name = "sold" }});
}
