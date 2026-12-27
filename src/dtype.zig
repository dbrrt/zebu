pub const DType = enum {
    i64,
    f64,
    boolean,
    utf8,
    date,
    datetime,
    list_i64,

    pub fn name(d: DType) []const u8 {
        return switch (d) {
            .i64 => "i64",
            .f64 => "f64",
            .boolean => "bool",
            .utf8 => "utf8",
            .date => "date",
            .datetime => "datetime",
            .list_i64 => "list[i64]",
        };
    }
};
