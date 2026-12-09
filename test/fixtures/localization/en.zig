pub const greeting = "Hello";
pub const farewell = "Goodbye";

pub const home = struct {
    pub const title = "Home";
};

pub const menu = struct {
    pub const file = struct {
        pub const save = "Save";
    };
};

pub const Key = "Key";
pub const Language = "Language";
pub const localizig = "localizig";
pub const welcome = .{
    .one = "Welcome, {name}! You have one new message.",
    .other = "Welcome, {name}! You have {count} new messages.",
};
