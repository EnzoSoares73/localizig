pub const greeting = "Olá";
pub const welcome = .{
    .one = "Bem-vindo, {name}! Você tem {count} nova mensagem.",
    .many = "Bem-vindo, {name}! Você tem {count} de novas mensagens.",
    .other = "Bem-vindo, {name}! Você tem {count} novas mensagens.",
};
pub const farewell = "Tchau";

pub const home = struct {
    pub const title = "Início";
};
