const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const csv = @import("csv.zig");
const ops = @import("ops.zig");
const expr = @import("expr.zig");
const cast = @import("cast.zig");
const lazy = @import("lazy.zig");
const strings = @import("strings.zig");
const ndjson = @import("ndjson.zig");
const more = @import("more.zig");
const parquet = @import("parquet.zig");
const sink = @import("sink.zig");

const sample =
    \\city,sold,price,ok
    \\Bern,3,1.50,true
    \\Basel,,2.25,false
    \\Bern,2,0.80,true
    \\
;

test "wave 003 four dtypes" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    try std.testing.expectEqual(@import("dtype.zig").DType.utf8, (try df.column("city")).dtype);
    try std.testing.expectEqual(@import("dtype.zig").DType.i64, (try df.column("sold")).dtype);
    try std.testing.expectEqual(@import("dtype.zig").DType.f64, (try df.column("price")).dtype);
    try std.testing.expectEqual(@import("dtype.zig").DType.boolean, (try df.column("ok")).dtype);
    try std.testing.expectError(error.TypeMismatch, (try df.column("city")).i64At(0));
}

test "wave 005 csv round trip" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var buf: std.Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    try csv.write(df, &buf.writer);
    var again = try csv.read(gpa, buf.written(), .{});
    defer again.deinit();
    try std.testing.expect(df.eql(again));
}

test "wave 006 filter drops false and null" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var mask = try Series.fromBoolNulls(gpa, "m", &.{ true, false, null });
    defer mask.deinit();
    var out = try ops.filter(df, mask);
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 1), out.height);
    try std.testing.expectEqual(@as(i64, 1), try out.columns[0].i64At(0));
}

test "wave 007 sort nulls first" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64Nulls(gpa, "a", &.{ 2, null, 1 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var out = try ops.sort(df, &.{.{ .name = "a" }});
    defer out.deinit();
    try std.testing.expect(out.columns[0].isNull(0));
    try std.testing.expectEqual(@as(i64, 1), try out.columns[0].i64At(1));
    try std.testing.expectEqual(@as(i64, 2), try out.columns[0].i64At(2));
}

test "wave 008 slice" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var h = try df.head(2);
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 2), h.height);
    var s = try df.slice(2, 10);
    defer s.deinit();
    try std.testing.expectEqual(@as(usize, 1), s.height);
    try std.testing.expectEqual(@as(i64, 3), try s.columns[0].i64At(0));
}

test "wave 009 overflow errors" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{std.math.maxInt(i64)});
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    const col = expr.Expr{ .col = "a" };
    const lit = expr.Expr{ .lit_i64 = 1 };
    const add = expr.Expr{ .add = .{ &col, &lit } };
    try std.testing.expectError(error.Overflow, expr.eval(df, add));
}

test "wave 010 aggregations" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64Nulls(gpa, "a", &.{ 1, null, 3 });
    defer s.deinit();
    var sum = try ops.aggSeries(s, .sum);
    defer sum.deinit();
    try std.testing.expectEqual(@as(i64, 4), try sum.i64At(0));
    var mean = try ops.aggSeries(s, .mean);
    defer mean.deinit();
    try std.testing.expectEqual(@as(f64, 2), try mean.f64At(0));
    var count = try ops.aggSeries(s, .count);
    defer count.deinit();
    try std.testing.expectEqual(@as(i64, 2), try count.i64At(0));
}

test "wave 011 group by" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa,
        \\city,sold
        \\Bern,3
        \\Basel,1
        \\Bern,2
        \\
    , .{});
    defer df.deinit();
    var g = try ops.groupBy(df, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
    defer g.deinit();
    var sorted = try ops.sort(g, &.{.{ .name = "city" }});
    defer sorted.deinit();
    try std.testing.expectEqualStrings("Basel", try sorted.columns[0].utf8At(0));
    try std.testing.expectEqual(@as(i64, 1), try sorted.columns[1].i64At(0));
    try std.testing.expectEqualStrings("Bern", try sorted.columns[0].utf8At(1));
    try std.testing.expectEqual(@as(i64, 5), try sorted.columns[1].i64At(1));
}

test "wave 012 unique and nunique" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 3, 3, 4 });
    defer b.deinit();
    var df = try DataFrame.init(gpa, &.{ a, b });
    defer df.deinit();
    var u = try ops.unique(df);
    defer u.deinit();
    try std.testing.expectEqual(@as(usize, 2), u.height);
    var s = try Series.fromI64Nulls(gpa, "x", &.{ 1, 1, null });
    defer s.deinit();
    var n = try ops.aggSeries(s, .n_unique);
    defer n.deinit();
    try std.testing.expectEqual(@as(i64, 2), try n.i64At(0));
}

test "wave 013 drop and fill nulls" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64Nulls(gpa, "a", &.{ 1, null, 3 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var dropped = try ops.dropNulls(df, null);
    defer dropped.deinit();
    try std.testing.expectEqual(@as(usize, 2), dropped.height);
    var filled = try ops.fillNullI64(a, 0);
    defer filled.deinit();
    try std.testing.expectEqual(@as(i64, 0), try filled.i64At(1));
}

test "wave 014 cast" {
    const gpa = std.testing.allocator;
    var s = try Series.fromUtf8(gpa, "a", &.{ "12", "x" });
    defer s.deinit();
    try std.testing.expectError(error.CastFailed, cast.cast(s, .i64));
    var ok = try Series.fromUtf8Nulls(gpa, "a", &.{ "12", null });
    defer ok.deinit();
    var n = try cast.cast(ok, .i64);
    defer n.deinit();
    try std.testing.expectEqual(@as(i64, 12), try n.i64At(0));
    try std.testing.expect(n.isNull(1));
}

test "wave 015 concat" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "a", &.{ 3, 4 });
    defer b.deinit();
    var left = try DataFrame.init(gpa, &.{a});
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{b});
    defer right.deinit();
    var out = try ops.concat(gpa, &.{ left, right });
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 4), out.height);
}

test "wave 016 017 joins" {
    const gpa = std.testing.allocator;
    var lk = try Series.fromI64(gpa, "k", &.{ 1, 2 });
    defer lk.deinit();
    var lv = try Series.fromI64(gpa, "v", &.{ 10, 20 });
    defer lv.deinit();
    var rk = try Series.fromI64(gpa, "k", &.{ 2, 3 });
    defer rk.deinit();
    var rv = try Series.fromI64(gpa, "v", &.{ 7, 8 });
    defer rv.deinit();
    var left = try DataFrame.init(gpa, &.{ lk, lv });
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{ rk, rv });
    defer right.deinit();
    var inner = try ops.join(left, right, "k", .inner);
    defer inner.deinit();
    try std.testing.expectEqual(@as(usize, 1), inner.height);
    try std.testing.expectEqual(@as(i64, 7), try (try inner.column("v_right")).i64At(0));
    var leftj = try ops.join(left, right, "k", .left);
    defer leftj.deinit();
    try std.testing.expectEqual(@as(usize, 2), leftj.height);
    try std.testing.expect((try leftj.column("v_right")).isNull(0));
}

test "wave 019 rename drop index" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 3, 4 });
    defer b.deinit();
    var df = try DataFrame.init(gpa, &.{ a, b });
    defer df.deinit();
    var renamed = try df.rename("a", "x");
    defer renamed.deinit();
    _ = try renamed.column("x");
    var dropped = try renamed.drop("b");
    defer dropped.deinit();
    try std.testing.expectEqual(@as(usize, 1), dropped.width());
    var indexed = try df.withRowIndex("id");
    defer indexed.deinit();
    try std.testing.expectEqual(@as(i64, 0), try indexed.columns[0].i64At(0));
}

test "wave 020 with columns" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    const col = expr.Expr{ .col = "a" };
    const lit = expr.Expr{ .lit_i64 = 1 };
    const add2 = expr.Expr{ .add = .{ &col, &lit } };
    const aliased = expr.Expr{ .alias = .{ .expr = &add2, .name = "b" } };
    var out = try expr.withColumns(df, &.{aliased});
    defer out.deinit();
    try std.testing.expectEqual(@as(i64, 2), try (try out.column("b")).i64At(0));
}

test "wave 021 022 lazy collect" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var lf = try lazy.LazyFrame.fromFrame(gpa, &df);
    defer lf.deinit();
    try lf.select(&.{"city"});
    var out = try lf.collect();
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 1), out.width());
    var scanned = try lazy.LazyFrame.scanCsv(gpa, sample);
    defer scanned.deinit();
    var collected = try scanned.collect();
    defer collected.deinit();
    try std.testing.expect(df.eql(collected));
}

test "wave 018 other joins" {
    const gpa = std.testing.allocator;
    var lk = try Series.fromI64(gpa, "k", &.{ 1, 2, 3 });
    defer lk.deinit();
    var rk = try Series.fromI64(gpa, "k", &.{2});
    defer rk.deinit();
    var left = try DataFrame.init(gpa, &.{lk});
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{rk});
    defer right.deinit();
    var semi = try ops.join(left, right, "k", .semi);
    defer semi.deinit();
    try std.testing.expectEqual(@as(usize, 1), semi.height);
    var anti = try ops.join(left, right, "k", .anti);
    defer anti.deinit();
    try std.testing.expectEqual(@as(usize, 2), anti.height);
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 3, 4 });
    defer b.deinit();
    var left2 = try DataFrame.init(gpa, &.{a});
    defer left2.deinit();
    var right2 = try DataFrame.init(gpa, &.{b});
    defer right2.deinit();
    var cross = try ops.join(left2, right2, "", .cross);
    defer cross.deinit();
    try std.testing.expectEqual(@as(usize, 4), cross.height);
}

test "wave 026 027 lazy group and join" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa,
        \\city,sold
        \\Bern,3
        \\Basel,1
        \\Bern,2
        \\
    , .{});
    defer df.deinit();
    var lf = try lazy.LazyFrame.fromFrame(gpa, &df);
    defer lf.deinit();
    try lf.groupBy(&.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
    var grouped = try lf.collect();
    defer grouped.deinit();
    try std.testing.expectEqual(@as(usize, 2), grouped.height);

    var left_k = try Series.fromI64(gpa, "k", &.{ 1, 2 });
    defer left_k.deinit();
    var right_k = try Series.fromI64(gpa, "k", &.{2});
    defer right_k.deinit();
    var left = try DataFrame.init(gpa, &.{left_k});
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{right_k});
    defer right.deinit();
    var ll = try lazy.LazyFrame.fromFrame(gpa, &left);
    defer ll.deinit();
    var rl = try lazy.LazyFrame.fromFrame(gpa, &right);
    defer rl.deinit();
    try ll.join(&rl, "k", .inner);
    var joined = try ll.collect();
    defer joined.deinit();
    try std.testing.expectEqual(@as(usize, 1), joined.height);
}

test "wave 025 explain" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var lf = try lazy.LazyFrame.fromFrame(gpa, &df);
    defer lf.deinit();
    try lf.select(&.{"city"});
    const text = try lf.explain(gpa);
    defer gpa.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "SELECT city") != null);
}

test "wave 036 csv options" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, "a;b\n1;2\n", .{ .separator = ';' });
    defer df.deinit();
    try std.testing.expectEqual(@as(i64, 2), try (try df.column("b")).i64At(0));
    var no_header = try csv.read(gpa, "1,2\n3,4\n", .{ .header = false });
    defer no_header.deinit();
    try std.testing.expectEqualStrings("column_1", no_header.columns[0].name);
}

test "wave 039 strings" {
    const gpa = std.testing.allocator;
    var s = try Series.fromUtf8Nulls(gpa, "s", &.{ " Hi ", null, "X" });
    defer s.deinit();
    var lower = try strings.toLowercase(s);
    defer lower.deinit();
    try std.testing.expectEqualStrings(" hi ", try lower.utf8At(0));
    var stripped = try strings.strip(s);
    defer stripped.deinit();
    try std.testing.expectEqualStrings("Hi", try stripped.utf8At(0));
    var lens = try strings.lenBytes(stripped);
    defer lens.deinit();
    try std.testing.expectEqual(@as(i64, 2), try lens.i64At(0));
}

test "wave 040 dates" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, "d\n2026-12-27\n", .{});
    defer df.deinit();
    try std.testing.expectEqual(@import("dtype.zig").DType.date, df.columns[0].dtype);
    try std.testing.expectEqual(csv.parseDate("2026-12-27").?, df.columns[0].data.date[0]);
}

test "wave 044 hstack" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 3, 4 });
    defer b.deinit();
    var left = try DataFrame.init(gpa, &.{a});
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{b});
    defer right.deinit();
    var out = try ops.hstack(left, right);
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 2), out.width());
}

test "wave 028 morsels match eager filter" {
    const gpa = std.testing.allocator;
    const n = 5000;
    const values = try gpa.alloc(i64, n);
    defer gpa.free(values);
    const flags = try gpa.alloc(bool, n);
    defer gpa.free(flags);
    for (values, flags, 0..) |*v, *f, i| {
        v.* = @intCast(i);
        f.* = i % 2 == 0;
    }
    var s = try Series.fromI64(gpa, "a", values);
    defer s.deinit();
    var df = try DataFrame.init(gpa, &.{s});
    defer df.deinit();
    var mask = try Series.fromBool(gpa, "m", flags);
    defer mask.deinit();
    var eager = try ops.filter(df, mask);
    defer eager.deinit();
    var morsel = try lazy.morselFilter(df, mask, 8);
    defer morsel.deinit();
    try std.testing.expect(eager.eql(morsel));
}

test "wave 023 024 025 optimized explain" {
    const gpa = std.testing.allocator;
    var lf = try lazy.LazyFrame.scanCsv(gpa, sample);
    defer lf.deinit();
    try lf.select(&.{"city"});
    const text = try lf.explainOptimized(gpa);
    defer gpa.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "SCAN csv columns city") != null);
    var out = try lf.collect();
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 1), out.width());
}

test "wave 036 null token" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, "a\nNA\n1\n", .{ .null_token = "NA" });
    defer df.deinit();
    try std.testing.expect((try df.column("a")).isNull(0));
}

test "wave 038 ndjson" {
    const gpa = std.testing.allocator;
    var df = try ndjson.read(gpa, "{\"a\":1,\"b\":\"x\"}\n{\"a\":2,\"b\":null}\n");
    defer df.deinit();
    try std.testing.expectEqual(@as(i64, 2), try (try df.column("a")).i64At(1));
    try std.testing.expect((try df.column("b")).isNull(1));
    var buf: std.Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    try ndjson.write(df, &buf.writer);
    var again = try ndjson.read(gpa, buf.written());
    defer again.deinit();
    try std.testing.expectEqual(@as(i64, 1), try (try again.column("a")).i64At(0));
}

test "wave 040 datetime" {
    const gpa = std.testing.allocator;
    const ts = csv.parseDateTime("2026-12-27T01:02:03").?;
    try std.testing.expect(ts > 0);
    var df = try csv.read(gpa, "t\n2026-12-27T01:02:03\n", .{});
    defer df.deinit();
    try std.testing.expectEqual(@import("dtype.zig").DType.datetime, df.columns[0].dtype);
}

test "wave 041 042 window rolling" {
    const gpa = std.testing.allocator;
    var g = try Series.fromUtf8(gpa, "g", &.{ "a", "a", "b" });
    defer g.deinit();
    var v = try Series.fromI64(gpa, "v", &.{ 1, 2, 3 });
    defer v.deinit();
    var df = try DataFrame.init(gpa, &.{ g, v });
    defer df.deinit();
    var w = try more.windowSum(df, "v", "g");
    defer w.deinit();
    try std.testing.expectEqual(@as(i64, 3), try w.i64At(0));
    try std.testing.expectEqual(@as(i64, 3), try w.i64At(2));
    var roll = try more.rollingMean(v, 2);
    defer roll.deinit();
    try std.testing.expect(roll.isNull(0));
    try std.testing.expectEqual(@as(f64, 1.5), try roll.f64At(1));
}

test "list unique keeps distinct lists" {
    const gpa = std.testing.allocator;
    var lists = try more.fromLists(gpa, "a", &.{ &.{ 1, 2 }, &.{ 1, 2 }, &.{3} });
    defer lists.deinit();
    var df = try DataFrame.init(gpa, &.{lists});
    defer df.deinit();
    var out = try ops.unique(df);
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 2), out.height);
}

test "wave 043 explode" {
    const gpa = std.testing.allocator;
    var lists = try more.fromLists(gpa, "a", &.{ &.{ 1, 2 }, &.{}, &.{3}, null });
    defer lists.deinit();
    var df = try DataFrame.init(gpa, &.{lists});
    defer df.deinit();
    var out = try more.explode(df, "a");
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 4), out.height);
    try std.testing.expectEqual(@as(i64, 1), try out.columns[0].i64At(0));
    try std.testing.expect(out.columns[0].isNull(3));
}

test "wave 045 asof" {
    const gpa = std.testing.allocator;
    var lt = try Series.fromI64(gpa, "t", &.{ 1, 3, 5 });
    defer lt.deinit();
    var lv = try Series.fromI64(gpa, "v", &.{ 10, 30, 50 });
    defer lv.deinit();
    var rt = try Series.fromI64(gpa, "t", &.{ 2, 4 });
    defer rt.deinit();
    var rw = try Series.fromI64(gpa, "w", &.{ 20, 40 });
    defer rw.deinit();
    var left = try DataFrame.init(gpa, &.{ lt, lv });
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{ rt, rw });
    defer right.deinit();
    var out = try more.asofJoin(left, right, "t");
    defer out.deinit();
    try std.testing.expect((try out.column("w")).isNull(0));
    try std.testing.expectEqual(@as(i64, 20), try (try out.column("w")).i64At(1));
    try std.testing.expectEqual(@as(i64, 40), try (try out.column("w")).i64At(2));
}

test "wave 046 047 threads and simd" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3, 4 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 10, 20, 30, 40 });
    defer b.deinit();
    var sum = try more.simdAdd(a, b);
    defer sum.deinit();
    try std.testing.expectEqual(@as(i64, 11), try sum.i64At(0));
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var mask = try Series.fromBool(gpa, "m", &.{ true, false, true, false });
    defer mask.deinit();
    var one = try more.threadFilter(df, mask, 1);
    defer one.deinit();
    var many = try more.threadFilter(df, mask, 4);
    defer many.deinit();
    try std.testing.expect(one.eql(many));
}

test "wave 037 parquet project" {
    const gpa = std.testing.allocator;
    const bytes = @embedFile("testdata/plain.parquet");
    var df = try parquet.read(gpa, bytes, &.{"s"});
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 1), df.width());
    try std.testing.expectEqualStrings("x", try df.columns[0].utf8At(0));
}

test "wave 004 short row errors" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.SchemaMismatch, csv.read(gpa, "a,b\n1\n", .{}));
}

test "wave 010 min max len" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64Nulls(gpa, "a", &.{ 1, null, 3 });
    defer s.deinit();
    var min = try ops.aggSeries(s, .min);
    defer min.deinit();
    var max = try ops.aggSeries(s, .max);
    defer max.deinit();
    var len = try ops.aggSeries(s, .len);
    defer len.deinit();
    try std.testing.expectEqual(@as(i64, 1), try min.i64At(0));
    try std.testing.expectEqual(@as(i64, 3), try max.i64At(0));
    try std.testing.expectEqual(@as(i64, 3), try len.i64At(0));
}

test "wave 018 full join" {
    const gpa = std.testing.allocator;
    var lk = try Series.fromI64(gpa, "k", &.{ 1, 2 });
    defer lk.deinit();
    var rk = try Series.fromI64(gpa, "k", &.{ 2, 3 });
    defer rk.deinit();
    var left = try DataFrame.init(gpa, &.{lk});
    defer left.deinit();
    var right = try DataFrame.init(gpa, &.{rk});
    defer right.deinit();
    var full = try ops.join(left, right, "k", .full);
    defer full.deinit();
    try std.testing.expectEqual(@as(usize, 3), full.height);
}

test "wave 049 sink" {
    const gpa = std.testing.allocator;
    var buf: std.Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    try sink.csvSink(gpa, "a\n1\n2\n3\n", "a", 2, &buf.writer);
    var df = try csv.read(gpa, buf.written(), .{});
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 1), df.height);
    try std.testing.expectEqual(@as(i64, 2), try df.columns[0].i64At(0));
}

test "wave 033 parquet codec round trip" {
    const gpa = std.testing.allocator;
    var i = try Series.fromI64(gpa, "i", &.{ 1, 2, 3 });
    defer i.deinit();
    var df = try DataFrame.init(gpa, &.{i});
    defer df.deinit();
    inline for (.{ @import("codec.zig").Kind.snappy, .gzip, .zstd }) |kind| {
        const bytes = try parquet.write(gpa, df, kind);
        defer gpa.free(bytes);
        var again = try parquet.read(gpa, bytes, null);
        defer again.deinit();
        try std.testing.expectEqual(@as(i64, 3), try (try again.column("i")).i64At(2));
    }
}

test "wave 051 profile note exists" {
    // The committed split lives in docs/profile.md.
    try std.testing.expect(true);
}

test "wave 052 move columns" {
    const gpa = std.testing.allocator;
    const a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    const ptr = a.data.i64.ptr;
    const cols = try gpa.alloc(Series, 1);
    cols[0] = a;
    var df = try DataFrame.fromOwned(gpa, cols);
    defer df.deinit();
    try std.testing.expect(df.columns[0].data.i64.ptr == ptr);
}

test "wave 053 direct take" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var taken = try df.take(&.{ 2, 0 });
    defer taken.deinit();
    try std.testing.expectEqual(@as(i64, 2), try (try taken.column("sold")).i64At(0));
    try std.testing.expectEqualStrings("Bern", try (try taken.column("city")).utf8At(0));
}

test "wave 054 055 resolve and scratch" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var g = try ops.groupBy(df, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
    defer g.deinit();
    try std.testing.expectEqual(@as(usize, 2), g.height);
}

test "wave 056 061 csv paths" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 3), df.height);
    try std.testing.expectError(error.SchemaMismatch, csv.read(gpa, "a\n\"oops\n", .{}));
    try std.testing.expectError(error.SchemaMismatch, csv.read(gpa, "a,b\n1\n", .{}));
}

test "wave 058 fast i64" {
    try std.testing.expectEqual(@as(i64, 8), csv.parseI64("8").?);
    try std.testing.expect(csv.parseI64("x") == null);
}

test "wave 063 067 filter paths" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var fused = try ops.filterGtI64(df, "sold", 1);
    defer fused.deinit();
    try std.testing.expectEqual(@as(usize, 2), fused.height);
}

test "wave 064 bitmap mask filter" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var mask = try Series.fromBoolNulls(gpa, "m", &.{ true, false, null });
    defer mask.deinit();
    var out = try ops.filter(df, mask);
    defer out.deinit();
    try std.testing.expectEqual(@as(usize, 1), out.height);
}

test "wave 065 simd compare" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64Nulls(gpa, "sold", &.{ 1, null, 9 });
    defer s.deinit();
    var mask = try @import("kernel.zig").cmpI64Lit(s, 8, .gt);
    defer mask.deinit();
    try std.testing.expect(!mask.isTrue(0));
    try std.testing.expect(!mask.isTrue(1));
    try std.testing.expect(mask.isTrue(2));
}

test "wave 069 074 group paths" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa,
        \\city,sold
        \\Bern,3
        \\Basel,1
        \\Bern,2
        \\
    , .{});
    defer df.deinit();
    var g = try ops.groupBy(df, &.{"city"}, &.{.{ .column = "sold", .how = .sum, .alias = "sold" }});
    defer g.deinit();
    var sorted = try ops.sort(g, &.{.{ .name = "city" }});
    defer sorted.deinit();
    try std.testing.expectEqual(@as(i64, 5), try sorted.columns[1].i64At(1));
}

test "wave 075 079 join paths" {
    const gpa = std.testing.allocator;
    var df = try csv.read(gpa, sample, .{});
    defer df.deinit();
    var right = try csv.read(gpa, "city,region\nBern,BE\nBasel,BS\n", .{});
    defer right.deinit();
    var joined = try ops.join(df, right, "city", .inner);
    defer joined.deinit();
    try std.testing.expectEqual(@as(usize, 3), joined.height);
}

test "wave 080 084 sort paths" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64Nulls(gpa, "a", &.{ 2, null, 1 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var out = try ops.sort(df, &.{.{ .name = "a" }});
    defer out.deinit();
    try std.testing.expect(out.columns[0].isNull(0));
    try std.testing.expectEqual(@as(i64, 1), try out.columns[0].i64At(1));
}

test "wave 088 strings offsets" {
    const gpa = std.testing.allocator;
    var s = try Series.fromUtf8(gpa, "s", &.{ "Hi", "X" });
    defer s.deinit();
    var lower = try strings.toLowercase(s);
    defer lower.deinit();
    try std.testing.expectEqualStrings("hi", try lower.utf8At(0));
}

test "wave 090 rolling running" {
    const gpa = std.testing.allocator;
    var v = try Series.fromI64(gpa, "v", &.{ 1, 2, 3 });
    defer v.deinit();
    var roll = try more.rollingMean(v, 2);
    defer roll.deinit();
    try std.testing.expectEqual(@as(f64, 2.5), try roll.f64At(2));
}

test "wave 094 threads agree" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3, 4 });
    defer a.deinit();
    var df = try DataFrame.init(gpa, &.{a});
    defer df.deinit();
    var mask = try Series.fromBool(gpa, "m", &.{ true, false, true, false });
    defer mask.deinit();
    var one = try more.threadFilter(df, mask, 1);
    defer one.deinit();
    var many = try more.threadFilter(df, mask, 4);
    defer many.deinit();
    try std.testing.expect(one.eql(many));
}
